import Foundation
import RasatCore

if CommandLine.arguments.contains("--probe") {
    // Headless check: prints two samples' worth of readings as JSON and exits.
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        await HeadlessProbe.run()
        done.signal()
    }
    done.wait()
} else {
    RasatApp.main()
}
