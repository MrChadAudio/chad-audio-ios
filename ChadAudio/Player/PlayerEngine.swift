import Foundation
import UIKit
import WebKit

// The player: one persistent WKWebView that hosts the official YouTube IFrame player (like the
// desktop app's VideoHost). The playback modes (Slowed + Reverb / Nightcore) work the same way as
// on the desktop: a script inside the YouTube frame changes the <video> element's playbackRate,
// turns pitch preservation off and routes the audio through a Web Audio reverb.

struct FxConfig: Equatable {
    var rate: Double = 1
    var pitch: Bool = true   // preserve pitch
    var wet: Double = 0      // reverb amount 0…1
}

/** avoids the retain cycle WKUserContentController → handler */
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

@MainActor
final class PlayerEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    weak var store: AppStore?

    private(set) var ready = false
    private var pending: (Track, Bool, Double)?
    private var fx = FxConfig()
    private var wantPlaying = false
    private var loadedId = ""

    /** fake https origin – YouTube requires a referrer / origin for embedded playback */
    static let origin = "https://com.chadaudio.ios"

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.allowsAirPlayForMediaPlayback = true
        cfg.websiteDataStore = .default()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: PlayerEngine.frameScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController = ucc
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: cfg)
        super.init()
        ucc.add(WeakHandler(self), name: "chad")
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isUserInteractionEnabled = false
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        webView.loadHTMLString(PlayerEngine.html, baseURL: URL(string: PlayerEngine.origin))

        NotificationCenter.default.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    // MARK: commands

    func load(_ t: Track, autoplay: Bool, startAt: Double = 0) {
        wantPlaying = autoplay
        let p = prettify(t)
        meta = (p.title, p.artist, coverURL(t.id, big: true)?.absoluteString ?? "")
        guard ready else { pending = (t, autoplay, startAt); return }
        loadedId = t.id
        js("load(\(jsString(t.id)), \(autoplay ? "true" : "false"), \(max(0, startAt)))")
        sendFx()
    }

    /** title / artist / artwork for the lock screen (set through the web Media Session) */
    private var meta: (title: String, artist: String, art: String) = ("", "", "")

    func play() { wantPlaying = true; js("play()") }
    func pause() { wantPlaying = false; js("pause()") }
    func seek(_ s: Double) { js("seek(\(max(0, s)))") }

    /** the downloaded file took over: the web player goes quiet (and stays out of the background resume) */
    func suspend() {
        wantPlaying = false
        pending = nil
        loadedId = ""
        js("stop()")
    }

    /** exact position + whether it is audible right now (for the hand-over to the downloaded file) */
    func currentTime(_ done: @escaping (Double, Bool) -> Void) {
        let want = wantPlaying
        webView.evaluateJavaScript("(function(){try{if(!ready||!player||!player.getCurrentTime)return [-1,-1];return [player.getCurrentTime()||0,player.getPlayerState()]}catch(e){return [-1,-1]}})()") { r, _ in
            let a = r as? [Any] ?? []
            let pos = (a.first as? NSNumber)?.doubleValue ?? -1
            let st = (a.count > 1 ? a[1] as? NSNumber : nil)?.intValue ?? -1
            done(pos, st == 1 || (want && (st == 3 || st == -1 || st == 5)))
        }
    }

    func setFx(_ f: FxConfig) {
        fx = f
        sendFx()
    }

    private func sendFx() {
        js("setFx({rate: \(fx.rate), pitch: \(fx.pitch ? "true" : "false"), wet: \(fx.wet), title: \(jsString(meta.title)), artist: \(jsString(meta.artist)), art: \(jsString(meta.art))})")
    }

    private func js(_ s: String) {
        webView.evaluateJavaScript(s, completionHandler: nil)
    }

    private func jsString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    // MARK: background playback
    // iOS pauses web media when the app leaves the foreground; the frame script hides the
    // visibility change from YouTube, and here we resume once more in case WebKit paused anyway.

    @objc private func didEnterBackground() {
        guard wantPlaying else { return }
        Task { @MainActor [weak self] in
            for delay in [0.25, 0.65, 1.1] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.wantPlaying else { return }
                self.js("play()")
            }
        }
    }

    @objc private func willEnterForeground() {
        sendFx()
    }

    // MARK: messages from the page

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let body = m.body as? [String: Any], let t = body["t"] as? String else { return }
        handle(t, body, mainFrame: m.frameInfo.isMainFrame)
    }

    private func handle(_ t: String, _ body: [String: Any], mainFrame: Bool) {
        switch t {
        case "ready":
            ready = true
            sendFx()
            if let p = pending { pending = nil; load(p.0, autoplay: p.1, startAt: p.2) }
        case "state":
            let s = (body["s"] as? Int) ?? -2
            store?.engineState(s)
        case "time":
            let pos = (body["pos"] as? Double) ?? 0
            let dur = (body["dur"] as? Double) ?? 0
            store?.engineTime(pos, dur)
        case "error":
            store?.engineError((body["code"] as? Int) ?? 0)
        case "botwall":
            store?.botWall()
        case "fxhello":
            sendFx()
        case "fxerr":
            NSLog("[ChadAudio] fx error: \((body["m"] as? String) ?? "")")
        case "remote":
            // lock screen / Control Center buttons, reported by the web Media Session of the player frame
            switch (body["a"] as? String) ?? "" {
            case "next": Task { await store?.next() }
            case "prev": store?.prev()
            case "seek": if let p = body["pos"] as? Double { store?.seek(p) }
            default: break
            }
        default:
            break
        }
    }

    // MARK: navigation (the web view takes no touches, so it can't navigate away)

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // the web process was killed (memory pressure) – rebuild the player and continue
        ready = false
        if let s = store, let cur = s.current, !s.isLocal {
            pending = (cur, wantPlaying, s.position)
        }
        webView.loadHTMLString(PlayerEngine.html, baseURL: URL(string: PlayerEngine.origin))
    }

    // MARK: page + frame scripts

    static let html = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
    <style>html,body{margin:0;padding:0;background:#000;width:100%;height:100%;overflow:hidden}#p{position:absolute;left:0;top:0;width:100%;height:100%;border:0}</style>
    </head><body><div id="p"></div>
    <script>
    var player=null, ready=false, pending=null, fx={rate:1,pitch:true,wet:0};
    function post(o){try{window.webkit.messageHandlers.chad.postMessage(o)}catch(e){}}
    var tag=document.createElement('script'); tag.src='https://www.youtube.com/iframe_api'; document.head.appendChild(tag);
    function onYouTubeIframeAPIReady(){
      player=new YT.Player('p',{width:'100%',height:'100%',host:'https://www.youtube.com',
        playerVars:{autoplay:0,controls:0,disablekb:1,fs:0,rel:0,iv_load_policy:3,cc_load_policy:0,modestbranding:1,playsinline:1,enablejsapi:1,
          origin:location.origin,widget_referrer:location.origin},
        events:{
          onReady:function(){ready=true;post({t:'ready'});if(pending){var p=pending;pending=null;load(p.id,p.auto,p.at);}},
          onStateChange:function(e){post({t:'state',s:e.data});sendFx();},
          onError:function(e){post({t:'error',code:e.data});}
        }});
      setInterval(function(){
        if(ready&&player&&player.getCurrentTime){post({t:'time',pos:player.getCurrentTime()||0,dur:player.getDuration()||0});}
      },500);
      setInterval(sendFx,1500);
    }
    function load(id,auto,at){
      if(!ready){pending={id:id,auto:auto,at:at};return;}
      if(auto) player.loadVideoById({videoId:id,startSeconds:at||0});
      else player.cueVideoById({videoId:id,startSeconds:at||0});
    }
    function play(){if(ready)player.playVideo();}
    function pause(){if(ready)player.pauseVideo();}
    function seek(s){if(ready)player.seekTo(s,true);}
    function stop(){pending=null;if(ready){try{player.stopVideo()}catch(e){}}}
    function setFx(c){fx=c;sendFx();}
    function sendFx(){
      var f=document.getElementById('p');
      if(f&&f.contentWindow){try{f.contentWindow.postMessage({chadFx:fx},'*')}catch(e){}}
    }
    </script></body></html>
    """

    /** injected into every frame; does its work inside the youtube.com player frame */
    static let frameScript = """
    (function(){
      if(!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname)) return;
      // keep playing in the background: never tell YouTube that the page got hidden
      try{
        Object.defineProperty(document,'hidden',{configurable:true,get:function(){return false}});
        Object.defineProperty(document,'visibilityState',{configurable:true,get:function(){return 'visible'}});
        Object.defineProperty(document,'webkitHidden',{configurable:true,get:function(){return false}});
      }catch(e){}
      document.addEventListener('visibilitychange',function(e){e.stopImmediatePropagation()},true);
      document.addEventListener('webkitvisibilitychange',function(e){e.stopImmediatePropagation()},true);
      window.addEventListener('pagehide',function(e){e.stopImmediatePropagation()},true);
      window.addEventListener('blur',function(e){e.stopImmediatePropagation()},true);
      if(window.top===window) return;

      // clean video: hide YouTube's own overlays (title bar, "More videos", pause/play glyphs, logo,
      // cards, end screens, captions) – the app draws its own controls
      (function(){
        var css='.ytp-chrome-top,.ytp-chrome-bottom,.ytp-gradient-top,.ytp-gradient-bottom,.ytp-title,.ytp-title-channel,'+
          '.ytp-pause-overlay,.ytp-pause-overlay-container,.ytp-watermark,.ytp-youtube-button,.ytp-large-play-button,'+
          '.ytp-bezel,.ytp-bezel-text-wrapper,.ytp-spinner,.ytp-show-cards-title,.ytp-cards-button,.ytp-cards-teaser,'+
          '.ytp-ce-element,.ytp-endscreen-content,.ytp-iv-player-content,.ytp-paid-content-overlay,.ytp-impression-link,'+
          '.ytp-caption-window-container,.ytp-contextmenu,.ytp-overflow-panel,.ytp-share-panel,.annotation,.iv-branding,'+
          '.ytp-cued-thumbnail-overlay,.ytp-player-content.ytp-iv-player-content'+
          '{display:none!important;opacity:0!important;visibility:hidden!important}'+
          '.html5-video-player,body{background:#000!important}';
        function add(){
          if(document.getElementById('chad-clean')) return;
          var st=document.createElement('style'); st.id='chad-clean'; st.textContent=css;
          (document.head||document.documentElement).appendChild(st);
        }
        if(document.documentElement) add();
        document.addEventListener('DOMContentLoaded',add);
      })();

      var cfg={rate:1,pitch:true,wet:0}, video=null, ctx=null, dry=null, wetG=null, hooked=null, adMuted=false;
      function post(o){try{window.webkit.messageHandlers.chad.postMessage(o)}catch(e){}}

      // lush stereo hall (~3.4 s), generated procedurally – same impulse as the desktop app
      function impulse(ac){
        var sr=ac.sampleRate, len=Math.floor(sr*3.4), ir=ac.createBuffer(2,len,sr);
        for(var ch=0;ch<2;ch++){
          var d=ir.getChannelData(ch), lp=0;
          var taps=ch===0?[0.011,0.019,0.027,0.041,0.053,0.071]:[0.013,0.023,0.031,0.044,0.061,0.079];
          for(var i=0;i<taps.length;i++){var idx=Math.floor(taps[i]*sr); if(idx<len) d[idx]+=(ch?-1:1)*0.55*Math.pow(0.78,i);}
          for(var j=0;j<len;j++){
            var t=j/sr, env=Math.exp(-t*2.3)*Math.min(1,t/0.08), damp=Math.min(0.92,0.18+t*0.32);
            lp=lp*damp+(Math.random()*2-1)*(1-damp);
            d[j]+=lp*env*1.6;
          }
        }
        return ir;
      }

      function graph(v){
        if(hooked===v) return;
        if(hooked) return; // a media element can only be routed once; the player reuses its <video>
        try{
          var AC=window.AudioContext||window.webkitAudioContext;
          ctx=new AC({latencyHint:'playback'});
          var src=ctx.createMediaElementSource(v);
          hooked=v;
          dry=ctx.createGain(); wetG=ctx.createGain(); dry.gain.value=1; wetG.gain.value=0;
          var pre=ctx.createDelay(0.2); pre.delayTime.value=0.028;
          var hp=ctx.createBiquadFilter(); hp.type='highpass'; hp.frequency.value=180;
          var conv=ctx.createConvolver(); conv.normalize=true; conv.buffer=impulse(ctx);
          var hc=ctx.createBiquadFilter(); hc.type='lowpass'; hc.frequency.value=7200;
          src.connect(dry).connect(ctx.destination);
          src.connect(pre).connect(hp).connect(conv).connect(hc).connect(wetG).connect(ctx.destination);
        }catch(e){post({t:'fxerr',m:String(e&&e.message||e)});}
      }

      function isAd(){var p=document.getElementById('movie_player');return !!(p&&p.classList.contains('ad-showing'));}
      function killAd(){
        var s=document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, button[class*="skip-ad"], .ytp-ad-skip-button-container button');
        if(s) s.click();
        try{ if(!video.muted){video.muted=true;adMuted=true;} video.playbackRate=16; if(isFinite(video.duration)&&video.duration>0) video.currentTime=video.duration; }catch(e){}
      }

      // lock screen: WebKit publishes this frame's media to the lock screen with ±15 s buttons.
      // Registering next/previous track handlers replaces them with track skipping.
      var metaKey='';
      function session(){
        var ms=navigator.mediaSession; if(!ms) return;
        try{
          ms.setActionHandler('nexttrack',function(){post({t:'remote',a:'next'})});
          ms.setActionHandler('previoustrack',function(){post({t:'remote',a:'prev'})});
          try{ms.setActionHandler('seekforward',null)}catch(e){}
          try{ms.setActionHandler('seekbackward',null)}catch(e){}
          try{ms.setActionHandler('seekto',function(d){if(d&&isFinite(d.seekTime))post({t:'remote',a:'seek',pos:d.seekTime})})}catch(e){}
          var k=(cfg.title||'')+'|'+(cfg.artist||'')+'|'+(cfg.art||'');
          if(cfg.title&&k!==metaKey&&window.MediaMetadata){
            metaKey=k;
            ms.metadata=new MediaMetadata({title:cfg.title,artist:cfg.artist||'',album:'Chad Audio Pro',
              artwork:cfg.art?[{src:cfg.art,sizes:'480x360',type:'image/jpeg'}]:[]});
          }
        }catch(e){}
      }

      function apply(){
        session();
        video=document.querySelector('video');
        if(!video) return;
        if(isAd()){killAd();return;}
        if(adMuted){try{video.muted=false}catch(e){} adMuted=false;}
        try{ video.preservesPitch=cfg.pitch; video.webkitPreservesPitch=cfg.pitch; }catch(e){}
        try{ if(Math.abs(video.playbackRate-cfg.rate)>0.001) video.playbackRate=cfg.rate; }catch(e){}
        if(cfg.wet>0) graph(video);
        if(ctx&&dry&&wetG){
          if(ctx.state==='suspended'||ctx.state==='interrupted'){try{ctx.resume()}catch(e){}}
          var now=ctx.currentTime, w=Math.max(0,Math.min(1,cfg.wet));
          dry.gain.setTargetAtTime(Math.cos(w*Math.PI/2),now,0.12);
          wetG.gain.setTargetAtTime(Math.sin(w*Math.PI/2),now,0.12);
        }
      }

      window.addEventListener('message',function(e){
        if(e.data&&typeof e.data==='object'&&e.data.chadFx){cfg=e.data.chadFx;apply();}
      });
      document.addEventListener('play',function(){setTimeout(apply,0)},true);
      document.addEventListener('ratechange',function(){ if(video&&!isAd()&&Math.abs(video.playbackRate-cfg.rate)>0.001) setTimeout(apply,0); },true);
      setInterval(apply,400);
      post({t:'fxhello'});
      // YouTube's "confirm you're not a bot" wall: the connection is flagged, not the song
      var wallAt = 0;
      setInterval(function(){
        try {
          var m = document.getElementById('movie_player');
          var r = m && m.getPlayerResponse && m.getPlayerResponse();
          var p = r && r.playabilityStatus;
          if (!p || p.status !== 'LOGIN_REQUIRED') return;
          var why = String(p.reason || '') + JSON.stringify(p.errorScreen || '');
          if (!/\\bbot\\b/i.test(why) || Date.now() - wallAt < 4000) return;
          wallAt = Date.now();
          post({t:'botwall'});
        } catch (x) {}
      }, 400);
    })();
    """
}
