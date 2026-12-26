import Foundation
import simd

struct SkyObjectInfo: Identifiable {
    let id: String
    let name: String
    let category: String
    let raDeg: Double
    let decDeg: Double
    let mag: Float
    let bv: Float
    let distance: String
    let spectralOrType: String
    let science: String
    let lore: String

    var eqVec: SIMD3<Float> {
        let r = raDeg * .pi / 180.0
        let d = decDeg * .pi / 180.0
        return SIMD3<Float>(Float(cos(d) * cos(r)), Float(cos(d) * sin(r)), Float(sin(d)))
    }
}

struct ConstellationGuide: Identifiable {
    let id = UUID()
    let name: String
    let lore: String
    let segments: [(Double, Double, Double, Double)]
}

enum SkyLoreCatalog {
    static let brightStars: [SkyObjectInfo] = [
        SkyObjectInfo(id: "star_Sirius", name: "Sirius", category: "Bright Star · Canis Major", raDeg: 101.287, decDeg: -16.716, mag: -1.46, bv: 0.0, distance: "8.6 ly", spectralOrType: "A1V Binary", science: "The brightest star in Earth's night sky—a brilliant blue-white main-sequence star orbited by the dense white dwarf Sirius B.", lore: "Known as the Dog Star, ancient Egyptians timed the life-giving flooding of the Nile to Sirius's predawn heliacal rising and revered it as Sopdet, goddess of renewal."),
        SkyObjectInfo(id: "star_Canopus", name: "Canopus", category: "Bright Star · Carina", raDeg: 95.988, decDeg: -52.696, mag: -0.74, bv: 0.15, distance: "310 ly", spectralOrType: "A9II Bright Giant", science: "The second-brightest star in the night sky, shining 10,000 times brighter than our Sun and used by deep-space probes for attitude navigation.", lore: "Named after the navigator of King Menelaus's ship during the Trojan War; ancient Arab desert travelers called it Suhayl, a beacon of southern horizons."),
        SkyObjectInfo(id: "star_Arcturus", name: "Arcturus", category: "Bright Star · Boötes", raDeg: 213.915, decDeg: 19.182, mag: -0.05, bv: 1.23, distance: "36.7 ly", spectralOrType: "K1.5III Orange Giant", science: "The brightest star in the northern celestial hemisphere—an ancient red-orange giant 25 times wider than the Sun, plunging steeply through the Milky Way disk.", lore: "Its Greek name means 'Guardian of the Bear,' following Ursa Major around the northern pole; Polynesian navigators called it Hōkūleʻa, the Star of Joy."),
        SkyObjectInfo(id: "star_Vega", name: "Vega", category: "Bright Star · Lyra", raDeg: 279.235, decDeg: 38.784, mag: 0.03, bv: 0.0, distance: "25.0 ly", spectralOrType: "A0V Fast Rotator", science: "A dazzling blue-white star spinning so fast it bulges at its equator, once used as the zero-point benchmark for the astronomical magnitude scale.", lore: "Forms the bright heart of Orpheus's celestial harp; in East Asian folklore, Vega is the Weaver Girl (Orihime / Zhinü) separated from Altair by the Milky Way river."),
        SkyObjectInfo(id: "star_Capella", name: "Capella", category: "Bright Star · Auriga", raDeg: 79.172, decDeg: 45.998, mag: 0.08, bv: 0.8, distance: "42.9 ly", spectralOrType: "G8III + G0III Quadruple", science: "A golden quadruple star system dominated by two giant yellow stars orbiting closely together—each ten times the diameter of the Sun.", lore: "Its Latin name means 'Little She-Goat,' representing Amalthea who nursed the infant Zeus; shepherds watched its autumn rising to mark the turn of the seasons."),
        SkyObjectInfo(id: "star_Rigel", name: "Rigel", category: "Bright Star · Orion", raDeg: 78.634, decDeg: -8.202, mag: 0.13, bv: -0.03, distance: "860 ly", spectralOrType: "B8Ia Blue Supergiant", science: "A colossal blue supergiant blazing roughly 120,000 times brighter than the Sun, illuminating the nearby Witch Head Nebula with fierce ultraviolet light.", lore: "From the Arabic Rijl Jauzah al-Yusra ('Left Foot of the Giant'), anchoring the lower-right corner of Orion the Hunter."),
        SkyObjectInfo(id: "star_Procyon", name: "Procyon", category: "Bright Star · Canis Minor", raDeg: 114.825, decDeg: 5.225, mag: 0.34, bv: 0.42, distance: "11.5 ly", spectralOrType: "F5IV-V Binary", science: "One of our closest stellar neighbors—a warm yellow-white subgiant paired with a faint white dwarf, forming the Winter Triangle with Sirius and Betelgeuse.", lore: "Greek for 'Before the Dog,' because Procyon rises just ahead of Sirius in northern latitudes, announcing the arrival of the brighter Dog Star."),
        SkyObjectInfo(id: "star_Betelgeuse", name: "Betelgeuse", category: "Bright Star · Orion", raDeg: 88.793, decDeg: 7.407, mag: 0.42, bv: 1.85, distance: "548 ly", spectralOrType: "M1-2 Red Supergiant", science: "A swollen red supergiant so enormous that if placed at the center of our Solar System, its surface would engulf Mars and reach toward Jupiter.", lore: "From the Arabic Yad al-Jauza ('Hand of the Giant'), marking Orion's glowing shoulder; astronomers watch it closely as a future supernova candidate."),
        SkyObjectInfo(id: "star_Altair", name: "Altair", category: "Bright Star · Aquila", raDeg: 297.696, decDeg: 8.868, mag: 0.76, bv: 0.22, distance: "16.7 ly", spectralOrType: "A7V Fast Rotator", science: "A nearby white star spinning once every 9 hours—so rapidly that it is flattened by 20% at its poles—forming the southern tip of the Summer Triangle.", lore: "From the Arabic al-Nasr al-Ta'ir ('The Flying Eagle'); in the Qixi and Tanabata legends, Altair is the Cowherd crossing a bridge of magpies to meet Vega."),
        SkyObjectInfo(id: "star_Aldebaran", name: "Aldebaran", category: "Bright Star · Taurus", raDeg: 68.98, decDeg: 16.509, mag: 0.86, bv: 1.54, distance: "65.3 ly", spectralOrType: "K5III Orange Giant", science: "A glowing orange giant 44 times wider than the Sun that appears in front of the Hyades star cluster, though it lies less than half as far away.", lore: "Arabic for 'The Follower,' because it trails the Pleiades across the night sky; ancient Persians honored it as one of the four Royal Stars guarding the heavens."),
        SkyObjectInfo(id: "star_Spica", name: "Spica", category: "Bright Star · Virgo", raDeg: 201.298, decDeg: -11.161, mag: 0.97, bv: -0.23, distance: "250 ly", spectralOrType: "B1III-IV Close Binary", science: "Two massive blue-white stars locked in a tight 4-day orbit so close that their mutual gravity stretches both stars into egg shapes.", lore: "Latin for 'Ear of Wheat,' held in the hand of the harvest maiden; Hipparchus compared Spica's position to ancient records to discover Earth's axial precession."),
        SkyObjectInfo(id: "star_Antares", name: "Antares", category: "Bright Star · Scorpius", raDeg: 247.352, decDeg: -26.432, mag: 1.06, bv: 1.83, distance: "550 ly", spectralOrType: "M1.5Iab Red Supergiant", science: "A massive crimson supergiant ~680 times the Sun's diameter, gleaming like a ruby heart inside the dust clouds of the Milky Way's central bulge.", lore: "Greek for 'Rival of Mars' (Anti-Ares), because its fiery red glow closely matches Mars whenever the red planet passes nearby along the ecliptic."),
        SkyObjectInfo(id: "star_Pollux", name: "Pollux", category: "Bright Star · Gemini", raDeg: 116.329, decDeg: 28.026, mag: 1.14, bv: 1.0, distance: "33.8 ly", spectralOrType: "K0III Orange Giant", science: "The closest giant star to Earth and the brightest star in Gemini, orbited by a confirmed gas-giant exoplanet named Thestias.", lore: "Named after the immortal twin brother of Castor in Greek mythology—together the two stars were invoked by ancient Mediterranean sailors for safe passage."),
        SkyObjectInfo(id: "star_Fomalhaut", name: "Fomalhaut", category: "Bright Star · Piscis Austrinus", raDeg: 344.413, decDeg: -29.622, mag: 1.16, bv: 0.09, distance: "25.1 ly", spectralOrType: "A3V + Debris Disk", science: "A bright young white star encircled by a vast icy debris ring—one of the first star systems where astronomers directly imaged dusty planet-forming belts.", lore: "Arabic for 'Mouth of the Southern Fish' and one of the four ancient Persian Royal Stars, standing solitary in the autumn southern sky."),
        SkyObjectInfo(id: "star_Deneb", name: "Deneb", category: "Bright Star · Cygnus", raDeg: 310.358, decDeg: 45.28, mag: 1.25, bv: 0.09, distance: "2,600 ly", spectralOrType: "A2Ia Blue-White Supergiant", science: "One of the most intrinsically luminous stars visible to the naked eye—nearly 200,000 times brighter than the Sun—crowning the Summer Triangle.", lore: "From the Arabic Dhanab ('Tail'), marking the tail feathers of Cygnus the Swan gliding down the luminous stream of the Milky Way."),
        SkyObjectInfo(id: "star_Regulus", name: "Regulus", category: "Bright Star · Leo", raDeg: 152.093, decDeg: 11.967, mag: 1.35, bv: -0.11, distance: "79.3 ly", spectralOrType: "B8IV Quadruple System", science: "A fast-spinning blue-white star sitting almost directly on the ecliptic plane, regularly occulted by the Moon and passed closely by planets.", lore: "Latin for 'Little King' (Heart of the Lion); another of the four ancient Royal Stars, tied across Babylon and Persia to sovereignty and seasonal turning points."),
        SkyObjectInfo(id: "star_Castor", name: "Castor", category: "Bright Star · Gemini", raDeg: 113.649, decDeg: 31.888, mag: 1.58, bv: 0.03, distance: "51.0 ly", spectralOrType: "Sextuple Star System", science: "Though it looks like a single crisp white star, Castor is actually a breathtaking gravitational dance of six stars arranged in three binary pairs.", lore: "The mortal twin of Pollux in Greek myth, celebrated as a master horseman; Zeus placed both brothers in the sky so they would never be parted."),
        SkyObjectInfo(id: "star_Bellatrix", name: "Bellatrix", category: "Bright Star · Orion", raDeg: 81.283, decDeg: 6.35, mag: 1.64, bv: -0.22, distance: "250 ly", spectralOrType: "B2III Blue Giant", science: "A scorching hot blue-white giant star radiating over 9,000 times the Sun's energy from Orion's western shoulder.", lore: "Latin for 'Female Warrior' (the Amazon Star), standing opposite crimson Betelgeuse across the upper frame of Orion."),
        SkyObjectInfo(id: "star_Alnilam", name: "Alnilam", category: "Bright Star · Orion", raDeg: 84.053, decDeg: -1.202, mag: 1.69, bv: -0.19, distance: "2,000 ly", spectralOrType: "B0Ia Blue Supergiant", science: "The center jewel of Orion's Belt—a remote, fiercely luminous blue supergiant blasting stellar winds at 2,000 kilometers per second.", lore: "From the Arabic al-Nizam ('String of Pearls'), linking Alnitak and Mintaka into the most recognizable three-star asterism on Earth."),
        SkyObjectInfo(id: "star_Alnitak", name: "Alnitak", category: "Bright Star · Orion", raDeg: 85.19, decDeg: -1.943, mag: 1.77, bv: -0.21, distance: "1,260 ly", spectralOrType: "O9.5Ib Triple System", science: "The easternmost star of Orion's Belt, whose intense radiation sculpts and illuminates the iconic Flame and Horsehead Nebulae right beside it.", lore: "Arabic for 'The Girdle'—in ancient Egyptian cosmology, Orion's three belt stars mirrored the alignment of the three Great Pyramids of Giza."),
        SkyObjectInfo(id: "star_Mintaka", name: "Mintaka", category: "Bright Star · Orion", raDeg: 83.002, decDeg: -0.299, mag: 2.23, bv: -0.22, distance: "1,200 ly", spectralOrType: "O9.5II Multiple Star", science: "Sitting almost dead-on the celestial equator, Mintaka rises due east and sets due west from anywhere on Earth, making it a timeless compass star.", lore: "Arabic for 'The Belt'—sailors and desert nomads used Mintaka to find true east and west without a magnetic compass."),
        SkyObjectInfo(id: "star_Dubhe", name: "Dubhe", category: "Bright Star · Ursa Major", raDeg: 165.932, decDeg: 61.751, mag: 1.79, bv: 1.07, distance: "123 ly", spectralOrType: "K0III Orange Giant", science: "The upper front rim of the Big Dipper's bowl; draw a line from Merak through Dubhe and extend it five times to land directly on Polaris.", lore: "From the Arabic al-Dubb ('The Bear'); across North America, Europe, and Asia, the Big Dipper was seen as a Great Bear, a Plow, or a Celestial Wagon."),
        SkyObjectInfo(id: "star_Merak", name: "Merak", category: "Bright Star · Ursa Major", raDeg: 165.46, decDeg: 56.382, mag: 2.37, bv: -0.02, distance: "79.7 ly", spectralOrType: "A1V White Star", science: "The lower pointer star of the Big Dipper's bowl, surrounded by a cool dusty disk similar to our Solar System's Kuiper Belt.", lore: "Arabic for 'The Loins of the Bear,' paired with Dubhe as the twin Pointer Stars guiding travelers toward True North for millennia."),
        SkyObjectInfo(id: "star_Mizar", name: "Mizar", category: "Bright Star · Ursa Major", raDeg: 200.981, decDeg: 54.925, mag: 2.23, bv: 0.02, distance: "82.9 ly", spectralOrType: "Quadruple + Alcor", science: "The bend in the Big Dipper's handle—famous as a naked-eye double star alongside faint Alcor, and the very first telescopic binary ever discovered.", lore: "Known as the 'Horse and Rider,' spotting tiny Alcor beside Mizar served as a classic eyesight test for Roman archers and Arab astronomers."),
        SkyObjectInfo(id: "star_Polaris", name: "Polaris", category: "Bright Star · Ursa Minor", raDeg: 37.954, decDeg: 89.264, mag: 1.98, bv: 0.6, distance: "433 ly", spectralOrType: "F7Ib Cepheid Supergiant", science: "Earth's current North Star—a pulsating yellow Cepheid supergiant sitting less than 0.7° from the north celestial pole, holding steady while the sky wheels around it.", lore: "Known in Norse lore as the Nail of the Sky and in Vedic tradition as Dhruva ('The Unmoving'); its altitude above the horizon equals your exact northern latitude."),
        SkyObjectInfo(id: "star_Pleiades (M45)", name: "Pleiades (M45)", category: "Bright Star · Taurus", raDeg: 56.871, decDeg: 24.105, mag: 1.6, bv: -0.09, distance: "444 ly", spectralOrType: "Open Star Cluster", science: "A dazzling cluster of over 1,000 hot young blue stars born ~100 million years ago, gliding through wisps of delicate blue reflection nebulosity.", lore: "The Seven Sisters of Greek myth, Subaru ('United') in Japan, and Matariki in Māori tradition—one of the oldest universally told sky stories in human history.")
    ]

    static let deepSkyObjects: [SkyObjectInfo] = [
        SkyObjectInfo(id: "dso_M31 · Andromeda Galaxy", name: "M31 · Andromeda Galaxy", category: "Deep-Sky · Andromeda", raDeg: 10.685, decDeg: 41.269, mag: 3.44, bv: 0.2, distance: "2.54M ly", spectralOrType: "Spiral Galaxy", science: "The nearest major spiral galaxy to the Milky Way—home to roughly one trillion stars and the most distant object easily visible to the naked eye.", lore: "First recorded in 964 CE by Persian astronomer Abd al-Rahman al-Sufi as the 'Little Cloud'; it is slowly approaching our Milky Way for a cosmic merger in ~4.5 billion years."),
        SkyObjectInfo(id: "dso_M42 · Orion Nebula", name: "M42 · Orion Nebula", category: "Deep-Sky · Orion", raDeg: 83.822, decDeg: -5.391, mag: 4.0, bv: 0.2, distance: "1,344 ly", spectralOrType: "Diffuse Emission Nebula", science: "A vast stellar nursery glowing in Orion's sword, where ultraviolet light from the newborn Trapezium stars lights up clouds of hydrogen gas forming new solar systems.", lore: "To the Maya, the glowing mist at the center of Orion's lower stars was the cosmic hearth fire of creation (Xibalba Be) at the dawn of the universe."),
        SkyObjectInfo(id: "dso_M13 · Hercules Cluster", name: "M13 · Hercules Cluster", category: "Deep-Sky · Hercules", raDeg: 250.423, decDeg: 36.461, mag: 5.8, bv: 0.2, distance: "22,200 ly", spectralOrType: "Globular Star Cluster", science: "A tightly packed sphere of over 300,000 ancient stars—some nearly 12 billion years old—sparkling like diamond dust through binoculars.", lore: "In 1974, astronomers beamed the famous Arecibo Radio Message toward M13 as humanity's symbolic greeting across the galaxy."),
        SkyObjectInfo(id: "dso_M8 · Lagoon Nebula", name: "M8 · Lagoon Nebula", category: "Deep-Sky · Sagittarius", raDeg: 270.904, decDeg: -24.387, mag: 6.0, bv: 0.2, distance: "4,100 ly", spectralOrType: "Emission Nebula", science: "A giant interstellar cloud split by a dark dust lane in the heart of Sagittarius, visible as a soft glowing patch under dark summer skies.", lore: "Lies near the direction of the Milky Way's central galactic core, glowing beside the bright teapot asterism of Sagittarius."),
        SkyObjectInfo(id: "dso_M57 · Ring Nebula", name: "M57 · Ring Nebula", category: "Deep-Sky · Lyra", raDeg: 283.396, decDeg: 33.029, mag: 8.8, bv: 0.2, distance: "2,570 ly", spectralOrType: "Planetary Nebula", science: "A luminous smoke-ring of ionized gas blown off by a dying Sun-like star, offering a preview of what our own Solar System's distant future will look like.", lore: "Tucked neatly between the bottom two stars of Lyra's parallelogram, discovered in 1779 by Antoine Darquier while tracking a comet."),
        SkyObjectInfo(id: "dso_M51 · Whirlpool Galaxy", name: "M51 · Whirlpool Galaxy", category: "Deep-Sky · Canes Venatici", raDeg: 202.47, decDeg: 47.195, mag: 8.4, bv: 0.2, distance: "31M ly", spectralOrType: "Grand-Design Spiral", science: "A textbook face-on spiral galaxy interacting gravitationally with its smaller companion NGC 5195, triggering dramatic bursts of new star formation.", lore: "In 1845, Lord Rosse sketched M51 with his giant Leviathan telescope—the very first galaxy whose spiral structure humanity ever saw."),
        SkyObjectInfo(id: "dso_M1 · Crab Nebula", name: "M1 · Crab Nebula", category: "Deep-Sky · Taurus", raDeg: 83.633, decDeg: 22.015, mag: 8.4, bv: 0.2, distance: "6,500 ly", spectralOrType: "Supernova Remnant", science: "The expanding glowing wreckage of a massive star that exploded, powered at its core by a city-sized neutron star spinning 30 times every second.", lore: "Recorded in 1054 CE by Chinese Song-dynasty astronomers as a brilliant 'Guest Star' visible even in broad daylight for 23 days.")
    ]

    static let constellations: [ConstellationGuide] = [
        ConstellationGuide(name: "Orion", lore: "The Hunter — one of the most iconic constellations on Earth, straddling the celestial equator with Betelgeuse, Rigel, and the three Belt stars.", segments: [(88.79, 7.41, 81.28, 6.35), (88.79, 7.41, 85.19, -1.94), (81.28, 6.35, 83.0, -0.3), (85.19, -1.94, 84.05, -1.2), (84.05, -1.2, 83.0, -0.3), (85.19, -1.94, 86.94, -9.67), (83.0, -0.3, 78.63, -8.2), (86.94, -9.67, 78.63, -8.2)]),
        ConstellationGuide(name: "Ursa Major", lore: "The Great Bear — home to the unmistakable Big Dipper asterism whose front two stars point straight to Polaris, the North Star.", segments: [(165.93, 61.75, 165.46, 56.38), (165.46, 56.38, 178.46, 53.69), (178.46, 53.69, 183.86, 57.03), (183.86, 57.03, 165.93, 61.75), (183.86, 57.03, 193.51, 55.96), (193.51, 55.96, 200.98, 54.93), (200.98, 54.93, 206.89, 49.31)]),
        ConstellationGuide(name: "Ursa Minor", lore: "The Little Bear — anchored at the tip of its tail by Polaris, the stationary North Star of northern skies.", segments: [(37.95, 89.26, 263.05, 86.59), (263.05, 86.59, 251.49, 82.04), (251.49, 82.04, 236.01, 77.79), (236.01, 77.79, 222.68, 74.16), (222.68, 74.16, 230.18, 71.83), (230.18, 71.83, 244.38, 75.76), (244.38, 75.76, 236.01, 77.79)]),
        ConstellationGuide(name: "Cassiopeia", lore: "The Queen — a bold W-shaped circumpolar constellation sitting opposite the Big Dipper across the North Star.", segments: [(2.3, 59.15, 10.13, 56.54), (10.13, 56.54, 14.18, 60.72), (14.18, 60.72, 21.45, 60.24), (21.45, 60.24, 28.6, 63.67)]),
        ConstellationGuide(name: "Cygnus", lore: "The Swan (Northern Cross) — soaring along the Milky Way with luminous supergiant Deneb at its tail.", segments: [(310.36, 45.28, 305.56, 40.26), (305.56, 40.26, 292.68, 27.96), (296.24, 45.13, 305.56, 40.26), (305.56, 40.26, 311.55, 33.97)]),
        ConstellationGuide(name: "Scorpius", lore: "The Scorpion — a dramatic J-shaped summer constellation centered on crimson supergiant Antares.", segments: [(240.08, -22.62, 241.36, -19.81), (241.36, -19.81, 247.35, -26.43), (247.35, -26.43, 252.54, -34.29), (252.54, -34.29, 263.4, -37.1)]),
        ConstellationGuide(name: "Leo", lore: "The Lion — a spring powerhouse led by bright Regulus and a distinctive backward question-mark 'Sickle'.", segments: [(152.09, 11.97, 151.83, 16.76), (151.83, 16.76, 154.99, 19.84), (154.99, 19.84, 154.17, 23.42), (152.09, 11.97, 168.56, 15.43), (168.56, 15.43, 177.26, 14.57), (177.26, 14.57, 168.53, 20.52), (168.53, 20.52, 154.99, 19.84)]),
        ConstellationGuide(name: "Canis Major", lore: "The Great Dog — faithfully following Orion's heels, crowned by dazzling Sirius, the brightest star in the night sky.", segments: [(101.29, -16.72, 95.67, -17.96), (101.29, -16.72, 107.1, -26.39), (107.1, -26.39, 104.66, -28.97), (107.1, -26.39, 111.02, -29.3)]),
        ConstellationGuide(name: "Lyra", lore: "The Harp — a compact summer jewel box led by brilliant Vega and harboring the famous Ring Nebula (M57).", segments: [(279.23, 38.78, 281.08, 37.6), (281.08, 37.6, 282.52, 33.36), (282.52, 33.36, 284.74, 32.69), (284.74, 32.69, 283.63, 36.9), (283.63, 36.9, 281.08, 37.6)]),
        ConstellationGuide(name: "Gemini", lore: "The Twins — two parallel winter figures crowned by Pollux and six-star system Castor.", segments: [(113.65, 31.89, 116.33, 28.03), (113.65, 31.89, 101.32, 25.13), (101.32, 25.13, 95.74, 22.51), (116.33, 28.03, 109.52, 21.98), (109.52, 21.98, 99.43, 16.4)])
    ]

    static let planetMeta: [String: (String, String, String, String)] = [
        "Sun": ("0.000016 ly (8.3 min)", "G2V Yellow Dwarf", "Our home star—containing 99.86% of the Solar System's mass and fusing 600 million tons of hydrogen into helium every second.", "Honored across every civilization as Sol, Helios, Ra, and Surya—the engine of seasons, calendars, and all life on Earth."),
        "Moon": ("384,400 km", "Natural Satellite", "Earth's tidally locked companion, stabilizing our planet's axial tilt and driving the rhythmic rise and fall of Earth's oceans.", "Its 29.5-day cycle of phases gave humanity its first calendars, inspiring myths of Selene, Luna, Chang'e, and Soma."),
        "Mercury": ("0.39–1.4 AU", "Terrestrial Planet", "The smallest and fastest-orbiting planet in our Solar System, zipping around the Sun in just 88 Earth days with extreme day-to-night temperature swings.", "Named after the swift wing-footed Roman messenger god because it darts quickly across the twilight horizon."),
        "Venus": ("0.28–1.7 AU", "Terrestrial Planet", "The brightest planet in Earth's sky, wrapped in reflective sulfuric acid clouds and a runaway greenhouse atmosphere hotter than Mercury.", "Revered as both the Morning Star and Evening Star—Inanna in Sumer, Aphrodite in Greece, and Venus in Rome."),
        "Mars": ("0.52–2.5 AU", "Terrestrial Planet", "The Red Planet—coated in iron-oxide dust, home to Olympus Mons (the Solar System's tallest volcano) and ancient dried river deltas.", "Its unmistakable rusty gleam led ancient cultures from Babylon to Rome to name it after their god of war and iron."),
        "Jupiter": ("4.2–6.2 AU", "Gas Giant", "The largest planet in our Solar System—more than twice as massive as all other planets combined—crowned by the centuries-old Great Red Spot storm.", "Named for the king of the Roman gods; Galileo's 1610 discovery of its four bright moons proved not everything revolves around Earth."),
        "Saturn": ("8.0–11.0 AU", "Ringed Gas Giant", "A golden gas giant encircled by dazzling icy rings spanning 282,000 km across yet often less than 100 meters thick, with giant moon Titan in orbit.", "Named for the Roman god of time and harvest—the slowest-moving naked-eye planet known to ancient skywatchers.")
    ]

    static func eqVecFromEcliptic(lonDeg: Double, latDeg: Double = 0.0) -> (Double, Double) {
        let eps = 23.43929 * .pi / 180.0
        let l = lonDeg * .pi / 180.0
        let b = latDeg * .pi / 180.0
        let sinD = sin(b) * cos(eps) + cos(b) * sin(eps) * sin(l)
        let y = sin(l) * cos(eps) - tan(b) * sin(eps)
        let x = cos(l)
        let ra = (atan2(y, x) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
        let dec = asin(max(-1.0, min(1.0, sinD))) * 180.0 / .pi
        return (ra, dec)
    }

    static func liveSolarSystem(date: Date = Date()) -> [SkyObjectInfo] {
        let jd = date.timeIntervalSince1970 / 86400.0 + 2440587.5
        let d = jd - 2451545.0
        let sunL = (280.460 + 0.9856474 * d).truncatingRemainder(dividingBy: 360.0)
        let sunG = (357.528 + 0.9856003 * d) * .pi / 180.0
        let sunLon = ((sunL + 1.915 * sin(sunG) + 0.020 * sin(2.0 * sunG)).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)

        let moonL = (218.316 + 13.176396 * d).truncatingRemainder(dividingBy: 360.0)
        let moonM = (134.963 + 13.064993 * d) * .pi / 180.0
        let moonF = (93.272 + 13.229350 * d) * .pi / 180.0
        let moonLon = ((moonL + 6.289 * sin(moonM)).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let moonLat = 5.128 * sin(moonF)

        var list: [SkyObjectInfo] = []
        func addBody(_ name: String, lon: Double, lat: Double, mag: Float) {
            let (ra, dec) = eqVecFromEcliptic(lonDeg: lon, latDeg: lat)
            let meta = planetMeta[name] ?? ("Solar System", "Planet", "", "")
            list.append(SkyObjectInfo(id: "body_\(name)", name: name, category: meta.1, raDeg: ra, decDeg: dec, mag: mag, bv: 0.6, distance: meta.0, spectralOrType: meta.1, science: meta.2, lore: meta.3))
        }
        addBody("Sun", lon: sunLon, lat: 0, mag: -26.7)
        addBody("Moon", lon: moonLon, lat: moonLat, mag: -12.6)

        let eR = (sunLon + 180.0) * .pi / 180.0
        let exE = cos(eR), eyE = sin(eR)
        let defs: [(String, Double, Double, Double, Float)] = [
            ("Mercury", 0.387, 252.25, 4.09233445, -0.4),
            ("Venus",   0.723, 181.98, 1.60213034, -4.1),
            ("Mars",    1.524, 355.43, 0.52403295, -0.8),
            ("Jupiter", 5.203, 34.35,  0.08309121, -2.4),
            ("Saturn",  9.537, 50.08,  0.03345965,  0.5)
        ]
        for (name, a, l0, n, mag) in defs {
            let lRad = (l0 + n * d) * .pi / 180.0
            let gx = a * cos(lRad) - exE
            let gy = a * sin(lRad) - eyE
            let geoLon = (atan2(gy, gx) * 180.0 / .pi + 360.0).truncatingRemainder(dividingBy: 360.0)
            addBody(name, lon: geoLon, lat: 0, mag: mag)
        }
        return list
    }

    static func eqToEnuMatrix(latDeg: Double, lonDeg: Double, date: Date = Date()) -> simd_float3x3 {
        let jd = date.timeIntervalSince1970 / 86400.0 + 2440587.5
        let d = jd - 2451545.0
        let gmst = (280.46061837 + 360.98564736629 * d).truncatingRemainder(dividingBy: 360.0)
        let lstRad = ((gmst + lonDeg).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0) * .pi / 180.0
        let latRad = latDeg * .pi / 180.0
        let sL = Float(sin(lstRad)), cL = Float(cos(lstRad)), sP = Float(sin(latRad)), cP = Float(cos(latRad))
        return simd_float3x3(SIMD3<Float>(-sL, -sP*cL, cP*cL), SIMD3<Float>(cL, -sP*sL, cP*sL), SIMD3<Float>(0, cP, sP))
    }
}
