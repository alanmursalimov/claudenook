import XCTest
@testable import NookCore

final class JavaGameDetectorTests: XCTestCase {
    let javaPath = "/Users/me/Library/Application Support/gdlauncher_carbon/data/runtime/java-runtime-gamma/"
        + "jre.bundle/Contents/Home/bin/java"

    func testMinecraftByName() {
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "Minecraft"))
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "Minecraft 1.21.4"))
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "java"))
    }

    func testRecognizesJava() {
        XCTAssertTrue(GameDetector.isJava(executablePath: javaPath))
        XCTAssertTrue(GameDetector.isJava(executablePath: "/usr/bin/java"))
        XCTAssertTrue(GameDetector.isJava(executablePath: "C:/runtime/bin/javaw"))
        XCTAssertTrue(GameDetector.isJava(executablePath: nil, name: "java"))
        XCTAssertFalse(GameDetector.isJava(executablePath: "/Applications/Xcode.app/Contents/MacOS/Xcode"))
        XCTAssertFalse(GameDetector.isJava(executablePath: "/usr/bin/javac"))
    }

    func testMinecraftJavaByArguments() {
        let vanilla = [javaPath, "-Xmx4G", "-cp", "libs.jar", "net.minecraft.client.main.Main", "--version", "1.21"]
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "java",
                                          executablePath: javaPath, arguments: vanilla))
        for launch in ["net.fabricmc.loader.impl.launch.knot.KnotClient", "org.quiltmc.loader.impl.launch.knot.KnotClient",
                       "cpw.mods.bootstraplauncher.BootstrapLauncher", "net.neoforged.fml.startup.Client"] {
            XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil,
                                              executablePath: "/opt/jdk/bin/java", arguments: ["java", launch]), launch)
        }
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, executablePath: "/opt/jdk/bin/java",
                                          arguments: ["java", "Main", "--gameDir", "/x", "--assetsDir", "/y"]))
        // Some other Java program.
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "java",
                                           executablePath: javaPath, arguments: [javaPath, "-jar", "server-tool.jar"]))
        // Minecraft arguments only count for a Java process.
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: "com.apple.Terminal", bundlePath: nil, name: "Terminal",
                                           executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
                                           arguments: ["Terminal", "net.minecraft.client.main.Main"]))
    }

    func testLaunchers() {
        for id in ["com.mojang.minecraftlauncher", "org.gorilladevs.GDLauncher", "org.prismlauncher.PrismLauncher",
                   "org.multimc.MultiMC", "com.overwolf.curseforge", "com.modrinth.theseus",
                   "com.moonsworth.client", "net.badlion.client"] {
            XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: id, bundlePath: nil), id)
        }
        for name in ["GDLauncher", "Prism Launcher", "MultiMC", "CurseForge", "Modrinth App", "Lunar Client",
                     "Badlion Client", "Minecraft Launcher"] {
            XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: "com.example.unknown", bundlePath: nil, name: name), name)
        }
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: "com.apple.Safari", bundlePath: nil, name: "Safari"))
    }

    func testWindowTitleFallback() {
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, name: "java",
                                          executablePath: javaPath, windowTitle: "Minecraft* 1.21.4 - Singleplayer"))
        XCTAssertTrue(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, windowTitle: "Minecraft 1.20.1"))
        // A browser showing a Minecraft page is not a game.
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: "com.apple.Safari", bundlePath: nil, name: "Safari",
                                           windowTitle: "Minecraft Wiki"))
        XCTAssertFalse(GameDetector.isGame(category: nil, bundleID: nil, bundlePath: nil, executablePath: javaPath,
                                           windowTitle: "IntelliJ IDEA"))
    }

    func testParsesProcessArguments() {
        func buffer(_ argc: Int32, exec: String, padding: Int, args: [String], env: [String]) -> [UInt8] {
            var bytes = withUnsafeBytes(of: argc.littleEndian) { Array($0) }
            bytes += Array(exec.utf8) + [0] + [UInt8](repeating: 0, count: padding)
            for arg in args + env { bytes += Array(arg.utf8) + [0] }
            return bytes
        }
        let args = ["/opt/jdk/bin/java", "-Xmx2G", "net.minecraft.client.main.Main"]
        XCTAssertEqual(GameDetector.parseProcessArguments(buffer(3, exec: "/opt/jdk/bin/java", padding: 5, args: args,
                                                                 env: ["HOME=/Users/me"])), args)
        // No padding, and the environment is left out.
        XCTAssertEqual(GameDetector.parseProcessArguments(buffer(1, exec: "/bin/x", padding: 0, args: ["x"], env: ["A=1"])), ["x"])
        // Cut short: what is there, no crash.
        let short = Array(buffer(3, exec: "/bin/x", padding: 2, args: args, env: []).prefix(20))
        XCTAssertLessThanOrEqual(GameDetector.parseProcessArguments(short).count, 3)
        XCTAssertEqual(GameDetector.parseProcessArguments([1, 0]), [])
        XCTAssertEqual(GameDetector.parseProcessArguments(buffer(0, exec: "/bin/x", padding: 0, args: [], env: [])), [])
        XCTAssertEqual(GameDetector.parseProcessArguments(buffer(-1, exec: "/bin/x", padding: 0, args: [], env: [])), [])
        XCTAssertEqual(GameDetector.parseProcessArguments(buffer(2, exec: "/bin/x", padding: 3, args: [], env: [])), [])
    }
}

final class GamingBrainTests: XCTestCase {
    let notch = 660.0...852.0

    func world(_ context: ScreenContext, _ activity: Activity, gaming: Bool = true) -> MascotWorld {
        MascotWorld(width: 1512, notch: notch, context: context, activity: activity, attention: .none,
                    ground: context == .windowed ? [0...1512] : nil, perches: [],
                    cursor: MascotPoint(x: 900, y: 500), gaming: gaming)
    }

    func run(_ brain: inout MascotBrain, _ world: MascotWorld, seconds: Double, seed: UInt64 = 1,
             each: (MascotBrain) -> Void = { _ in }) {
        var rng = SeededRandom(seed: seed)
        for _ in 0..<Int(seconds * 30) {
            brain.step(dt: 1.0 / 30, world: world, rng: &rng)
            each(brain)
        }
    }

    func testWorksWithTheHeadsetOnWhileGaming() {
        for context in [ScreenContext.fullscreen, .windowed, .desktop] {
            var brain = MascotBrain(x: 200)
            run(&brain, world(context, .thinking), seconds: 20) { b in
                XCTAssertTrue(b.state.headset, "\(context): headset on the whole time")
            }
            XCTAssertTrue([MascotPose.type, .hoverType].contains(brain.state.pose), "\(context): \(brain.state.pose)")
            XCTAssertTrue(brain.state.headset)
        }
    }

    func testGamingAloneWatchesWithTheHeadset() {
        for context in [ScreenContext.fullscreen, .windowed, .desktop] {
            var brain = MascotBrain(x: 200)
            run(&brain, world(context, .idle), seconds: 10)
            XCTAssertTrue([MascotPose.watch, .hoverWatch].contains(brain.state.pose), "\(context): \(brain.state.pose)")
            XCTAssertTrue(brain.state.headset)
        }
    }

    func testKeepsTheHeadsetOnWhileWaiting() {
        var brain = MascotBrain(x: 200)
        run(&brain, world(.fullscreen, .thinking), seconds: 10)
        run(&brain, world(.fullscreen, .waiting), seconds: 10) { b in
            XCTAssertTrue(b.state.headset)
        }
        XCTAssertTrue(brain.state.headset)
        // Back to the game once the work is done; off when the game closes.
        run(&brain, world(.fullscreen, .idle), seconds: 10)
        XCTAssertEqual(brain.state.pose, .watch)
        run(&brain, world(.fullscreen, .idle, gaming: false), seconds: 0.1)
        XCTAssertFalse(brain.state.headset)
    }
}
