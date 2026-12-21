import SwiftUI
import UIKit

// Key words in the lyrics get their own look (port of the desktop's LyricFx): "fire" burns in flame
// colours with a flame, "freeze" frosts over, "silence" gets a mute sign, "Hennessy" a bottle, "God" a
// holy glow with a cross, "Kush" / "Ott" / "Gras" a green cannabis leaf … English and German words, whole words only.

enum LyricFx {
    struct Style {
        let colors: [Color]
        let start: UnitPoint
        let end: UnitPoint
        /** glow colour (and the icon's colour) */
        let glow: Color
        let icon: String?
        /** drawn icons where SF Symbols has none */
        var custom: Custom? = nil
    }
    enum Custom { case bottle, cross, leaf }

    private static let words: [(String, String)] = [
        ("holy", "god gods jesus christ lord pray prayer prayers praying prayed bless blessed blessing blessings holy amen church faith gospel hallelujah heilig gott christus herr beten bete betet gebet gebete gesegnet segen kirche glaube halleluja"),
        ("fire", "fire fires fired flame flames flamin flaming burn burns burning burnin burned burnt blaze blazing inferno lit hot heat feuer flammen flamme brennt brennen brenn brennend heiß hitze glut"),
        ("ice", "ice icy freeze freezing freezin frozen froze cold colder coldest chill chilly snow snowing frost frosty winter kalt kälter kälte eis eisig eiskalt frieren friert gefroren schnee"),
        ("mute", "silence silent silently quiet quietly hush shh shhh mute muted whisper whispers whispering stille leise schweigen schweig ruhe flüstern"),
        ("money", "money cash dollar dollars bands racks rich richer bills guap moneys paid pay geld cashflow kohle scheine euro euros reich reicher para"),
        ("shine", "diamond diamonds gold golden shine shining shinin bling glitter jewels jewelry gem gems chains drip glanz glänzen glänzt diamant diamanten schmuck ketten kette"),
        ("love", "love loved loving lovin lover lovers heart hearts kiss kisses kissing liebe lieben liebst liebt lieb herz herzen kuss küss küssen verliebt"),
        ("broken", "broken break breaking breakin heartbreak heartbroken pain hurt hurts hurting scars scar shattered kaputt zerbrochen gebrochen schmerz schmerzen weh narben narbe"),
        ("shock", "electric lightning thunder shock shocked volt volts blitz blitze donner strom"),
        ("ghost", "ghost ghosts ghosted ghosting phantom geist geister gespenst"),
        ("dark", "dark darker darkest darkness shadow shadows dunkel dunkler dunkelheit schatten finster"),
        ("devil", "devil devils demon demons hell satan sinner sinners sin sins teufel hölle dämon dämonen sünde sünden sünder"),
        ("heaven", "heaven heavens angel angels halo paradise himmel engel paradies"),
        ("death", "dead death dying grave graves killer skull rip tot tote tod sterben stirb grab totenkopf"),
        ("rain", "rain raining rainin tears tear cry crying cryin cried regen regnet tränen träne weinen weint"),
        ("ocean", "ocean oceans sea seas wave waves water river tide meer meere ozean welle wellen wasser fluss"),
        ("high", "fly flying flyin high higher sky skies rise rising float floating space hoch höher fliegen flieg fliegt schweben steigen"),
        ("fall", "fall falling fallin fell fallen drown drowning sink sinking fällt ertrinken sinken stürzen absturz"),
        ("night", "night nights tonight midnight moon moonlight nacht nächte nachts mitternacht mond mondlicht"),
        ("sun", "sun sunshine sunlight sunny summer sunrise sunset sonne sonnenschein sommer"),
        ("dream", "dream dreams dreaming dreamin sleep sleeping asleep traum träume träumen träum schlaf schlafen"),
        ("free", "free freedom frei freiheit"),
        ("alone", "alone lonely loneliness allein alleine einsam einsamkeit"),
        ("party", "party partying dance dancing dancin club clubbing turnt feiern feier tanzen tanz tanzt disco"),
        ("crazy", "crazy insane psycho dizzy wild wilder madness mad verrückt wahnsinn wahnsinnig irre"),
        ("lies", "lie lies lying liar liars fake fakes fraud lüge lügen lügner lügst falsch"),
        ("fight", "war wars fight fights fighting battle soldier kriege krieg kampf kämpfen kämpf schlacht soldat"),
        ("boom", "boom bomb bombs bang explode explosion crash shake shakin shaking earthquake bombe knall explodieren beben"),
        ("car", "car cars whip whips drive driving drivin ride riding benz lambo ferrari porsche bentley auto autos fahren fahr fährt"),
        ("phone", "phone phones call calls calling callin ring ringing handy anruf anrufen ruf"),
        ("world", "world worlds globe welt erde"),
        ("booze", "hennessy henny whiskey whisky tequila vodka rum liquor cognac bourbon patron patrón alcohol alkohol drunk bottle bottles flasche flaschen schnaps jäger jägermeister wodka besoffen betrunken"),
        ("beer", "beer beers bier"),
        ("bubbly", "champagne moet moët rosé wine wein sekt champagner"),
        ("weed", "weed weeds kush ganja marijuana marihuana cannabis joint joints blunt blunts spliff spliffs reefer doobie doobies zaza sativa indica stoned stoner stoners thc cbd bong bongs grass gras graß ott tüte tüten dübel haze haschisch hasch kiffen kiff kifft kiffe kiffer gekifft bubatz"),
        ("smoke", "smoke smokin smoking smoked rauch rauchen qualm kippe"),
        ("crown", "king kings queen queens crown throne könig könige königin krone thron"),
        ("slow", "slow slowly slower langsam"),
        ("fast", "fast faster speed speeding quick racing run running runnin schnell schneller rasen tempo rennen renn"),
        ("blood", "blood bloody bleed bleeding blut blutig bluten"),
        ("star", "star stars superstar stern sterne"),
    ]

    private static let lookup: [String: String] = {
        var m: [String: String] = [:]
        for (fx, list) in words { for w in list.split(separator: " ") where m[String(w)] == nil { m[String(w)] = fx } }
        return m
    }()

    private static func g(_ hex: [String]) -> [Color] { hex.map { Color(hex: $0) } }
    private static let up = (UnitPoint.bottom, UnitPoint.top)
    private static let down = (UnitPoint.top, UnitPoint.bottom)
    private static let across = (UnitPoint.leading, UnitPoint.trailing)

    private static func st(_ hex: [String], _ dir: (UnitPoint, UnitPoint), _ glow: String, _ icon: String?, _ custom: Custom? = nil) -> Style {
        Style(colors: g(hex), start: dir.0, end: dir.1, glow: Color(hex: glow), icon: icon, custom: custom)
    }

    private static let gold = ["#b8860b", "#ffd35a", "#fffbe6", "#ffd35a", "#b8860b"]
    private static let red = ["#ff6b6b", "#c40018", "#6a000c"]

    static let styles: [String: Style] = [
        "fire": st(["#ff2a00", "#ff7a00", "#ffd24a", "#fff6c8"], up, "#ff7a1a", "flame.fill"),
        "ice": st(["#d9f6ff", "#8fdcff", "#ffffff", "#6fc4ff", "#e6fbff"], across, "#8fdcff", "snowflake"),
        "mute": st(["#c9ced8", "#9aa3b5"], down, "#9aa3b5", "speaker.slash.fill"),
        "money": st(["#c9ffd9", "#3ddc84", "#1fae5f"], down, "#4dff9a", "dollarsign"),
        "shine": st(gold, across, "#ffd35a", "diamond.fill"),
        "crown": st(gold, across, "#ffd35a", "crown.fill"),
        "star": st(gold, across, "#ffd35a", "star.fill"),
        "love": st(["#ffc2d6", "#ff4f8b"], down, "#ff4f8b", "heart.fill"),
        "shock": st(["#fffbd1", "#ffe94a", "#ffb800"], down, "#ffe94a", "bolt.fill"),
        "ghost": st(["#ffffff", "#c8d2ff"], down, "#dfe6ff", nil),
        "dark": st(["#8a80b8", "#3a3352"], down, "#8a6cff", nil),
        "devil": st(red, down, "#ff2440", nil),
        "blood": st(red, down, "#ff2440", "drop.fill"),
        "heaven": st(["#ffffff", "#fff1b8"], down, "#fff8d6", "sparkles"),
        "death": st(["#f2f2f2", "#8a8f99"], down, "#cfd3da", nil),
        "rain": st(["#cfe6ff", "#5aa9ff", "#2b6fd6"], down, "#5aa9ff", "cloud.rain.fill"),
        "high": st(["#8ec5ff", "#ffffff"], up, "#a7d8ff", nil),
        "fall": st(["#ffffff", "#7e8ca6"], down, "#8a9bb5", nil),
        "crazy": st(["#ff4fd8", "#7b6bff", "#4fe3ff", "#6bff8a", "#ffe14f", "#ff4fd8"], across, "#ff6bf0", nil),
        "boom": st(["#fff1c2", "#ff9a3d", "#e0401a"], down, "#ff9a3d", "burst.fill"),
        "booze": st(["#ffe2a8", "#d88a2b", "#8a4a12"], down, "#e0a03c", nil, .bottle),
        "beer": st(["#fffbe8", "#ffc93d", "#e09a12"], down, "#ffc93d", "mug.fill"),
        "bubbly": st(["#f7d48a", "#fff6dc", "#f2c46a"], across, "#ffe6b0", "wineglass.fill"),
        "smoke": st(["#f0f0f5", "#969aaa"], down, "#c8ccd4", nil),
        "weed": st(["#d8ffc9", "#7be35f", "#2f9e3a"], down, "#5fd34c", nil, .leaf),
        "slow": st(["#c9ced8", "#8f97a8"], down, "#9aa3b5", nil),
        "fast": st(["#7fe6ff", "#ffffff"], across, "#7fe6ff", nil),
        "holy": st(["#ffffff", "#fff6d6", "#ffd56a"], down, "#ffe9a8", nil, .cross),
        "broken": st(["#ffd0da", "#ff5c7a", "#c22a48"], down, "#ff5c7a", "heart.slash.fill"),
        "ocean": st(["#0e8bd6", "#6ff0ff", "#1a6dff", "#6ff0ff", "#0e8bd6"], across, "#33c6ff", "water.waves"),
        "night": st(["#e8ecff", "#8aa2ff", "#4a58c8"], down, "#8aa2ff", "moon.fill"),
        "sun": st(["#fff3b0", "#ffc93d", "#ff8a1f"], down, "#ffb63d", "sun.max.fill"),
        "dream": st(["#f3e8ff", "#c9a8ff", "#9fd3ff"], across, "#c9a8ff", "cloud.fill"),
        "free": st(["#4fd9b0", "#ffffff"], up, "#9fffe0", "bird.fill"),
        "alone": st(["#c9ced8", "#6f7686"], down, "#8f97a8", nil),
        "party": st(["#ff4fd8", "#ffd84f", "#4fffb0", "#4fc3ff", "#b44fff", "#ff4fd8"], across, "#ff6bd8", "party.popper.fill"),
        "lies": st(["#e8ebff", "#b0b8ff"], down, "#b0b8ff", nil),
        "fight": st(["#ffd9c2", "#ff6a3d", "#a8251a"], down, "#ff6a3d", "figure.boxing"),
        "car": st(["#ff7b7b", "#ffffff", "#ff7b7b"], across, "#ff4f4f", "car.fill"),
        "phone": st(["#e6ffee", "#7dffa8"], down, "#7dffa8", "phone.fill"),
        "world": st(["#3fae6a", "#5fd1ff", "#3fae6a"], across, "#5fd1ff", "globe.europe.africa.fill"),
    ]

    /** the effect of a word, if it has one ("Fire!" → fire, "burnin'" → fire) */
    static func of(_ word: String) -> Style? {
        let k = word.lowercased()
            .trimmingCharacters(in: CharacterSet.letters.inverted)
            .replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        guard !k.isEmpty, let fx = lookup[k] else { return nil }
        return styles[fx]
    }

    /** the glow of a line: the colour of its first key word */
    static func glow(_ line: String) -> Color? {
        for w in line.split(separator: " ") { if let s = of(String(w)) { return s.glow } }
        return nil
    }

    /** one key word: gradient text + its icon. alpha fades it (lines that are not sung right now),
     *  shift slides the gradient along (shimmer while the line is sung) */
    static func word(_ w: String, alpha: Double = 1, shift: Double = 0, iconSize: CGFloat = 20) -> Text? {
        guard let s = of(w) else { return nil }
        let cols = s.colors.map { $0.opacity(alpha) }
        let grad = LinearGradient(colors: cols,
                                  startPoint: UnitPoint(x: s.start.x - shift, y: s.start.y),
                                  endPoint: UnitPoint(x: s.end.x - shift, y: s.end.y))
        var t = Text(w).foregroundStyle(grad)
        if let img = iconImage(s, size: iconSize) {
            t = t + Text(" ") + Text(img).font(.system(size: iconSize * 0.82, weight: .bold)).baselineOffset(1).foregroundStyle(s.glow.opacity(alpha))
        }
        return t
    }

    /** a whole line with its key words styled; plain words keep the colour set on the view */
    static func text(_ line: String, alpha: Double = 1, iconSize: CGFloat = 20) -> Text {
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var out = Text("")
        for (i, p) in parts.enumerated() {
            let t = word(p, alpha: alpha, iconSize: iconSize) ?? Text(p)
            out = i == 0 ? t : out + Text(" ") + t
        }
        return out
    }

    private static func iconImage(_ s: Style, size: CGFloat) -> Image? {
        if let c = s.custom { return Image(uiImage: drawn(c, size: size * 0.86)) }
        if let n = s.icon { return Image(systemName: n) }
        return nil
    }

    /** bottle, cross and the cannabis leaf, drawn once as template images (SF Symbols has none of them) */
    // drawn at the text's size (an image in a Text is not scaled by the font)
    private static var cache: [String: UIImage] = [:]
    private static func drawn(_ c: Custom, size: CGFloat) -> UIImage {
        let key = "\(c)-\(Int(size))"
        if let im = cache[key] { return im }
        let side: CGFloat = max(8, size.rounded())
        let im = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            UIColor.black.setFill()
            UIColor.black.setStroke()
            let k = side / 24
            switch c {
            case .cross:
                let p = UIBezierPath()
                p.append(UIBezierPath(rect: CGRect(x: 10.6 * k, y: 1.5 * k, width: 2.8 * k, height: 21 * k)))
                p.append(UIBezierPath(rect: CGRect(x: 5 * k, y: 7.5 * k, width: 14 * k, height: 2.8 * k)))
                p.fill()
            case .leaf:
                // seven fingers from the leaf's base at (12, 15), longest in the middle, and a short stem
                let base = CGPoint(x: 12 * k, y: 15 * k)
                let fingers: [(CGFloat, CGFloat, CGFloat)] = [(0, 12.5, 1.55), (-30, 10.5, 1.45), (30, 10.5, 1.45), (-62, 8, 1.25), (62, 8, 1.25), (-98, 5, 0.95), (98, 5, 0.95)]
                for (deg, len, wid) in fingers {
                    let L = len * k, w = wid * k
                    let b = UIBezierPath()
                    b.move(to: .zero)
                    b.addCurve(to: CGPoint(x: 0, y: -L), controlPoint1: CGPoint(x: -w, y: -L * 0.22), controlPoint2: CGPoint(x: -w * 0.9, y: -L * 0.68))
                    b.addCurve(to: .zero, controlPoint1: CGPoint(x: w * 0.9, y: -L * 0.68), controlPoint2: CGPoint(x: w, y: -L * 0.22))
                    b.close()
                    b.apply(CGAffineTransform(rotationAngle: deg * .pi / 180))
                    b.apply(CGAffineTransform(translationX: base.x, y: base.y))
                    b.fill()
                }
                UIBezierPath(roundedRect: CGRect(x: 11.3 * k, y: 14.5 * k, width: 1.4 * k, height: 7.5 * k), cornerRadius: 0.7 * k).fill()
            case .bottle:
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 10 * k, y: 2 * k))
                p.addLine(to: CGPoint(x: 14 * k, y: 2 * k))
                p.addLine(to: CGPoint(x: 14 * k, y: 6.5 * k))
                p.addCurve(to: CGPoint(x: 17 * k, y: 12.6 * k), controlPoint1: CGPoint(x: 14 * k, y: 8.5 * k), controlPoint2: CGPoint(x: 17 * k, y: 10 * k))
                p.addLine(to: CGPoint(x: 17 * k, y: 20 * k))
                p.addQuadCurve(to: CGPoint(x: 15 * k, y: 22 * k), controlPoint: CGPoint(x: 17 * k, y: 22 * k))
                p.addLine(to: CGPoint(x: 9 * k, y: 22 * k))
                p.addQuadCurve(to: CGPoint(x: 7 * k, y: 20 * k), controlPoint: CGPoint(x: 7 * k, y: 22 * k))
                p.addLine(to: CGPoint(x: 7 * k, y: 12.6 * k))
                p.addCurve(to: CGPoint(x: 10 * k, y: 6.5 * k), controlPoint1: CGPoint(x: 7 * k, y: 10 * k), controlPoint2: CGPoint(x: 10 * k, y: 8.5 * k))
                p.close()
                p.lineWidth = 1.8 * k
                p.lineJoinStyle = .round
                p.stroke()
                // the drink inside
                UIBezierPath(roundedRect: CGRect(x: 7.9 * k, y: 15.5 * k, width: 8.2 * k, height: 5.7 * k), cornerRadius: 1.2 * k).fill()
            }
        }.withRenderingMode(.alwaysTemplate)
        cache[key] = im
        return im
    }
}
