import ClothModule
import Foundation
import GTCore

// `ClothTestWorker worker <job folder>`, as the job center starts it.
exit(await Worker.run(jobFolder: URL(fileURLWithPath: CommandLine.arguments[2]), runners: ClothModule.jobRunners))
