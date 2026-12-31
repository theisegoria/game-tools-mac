import Foundation
import GTCore
import VoxelModule

// `VoxelTestWorker worker <job folder>`, as the job center starts it.
exit(await Worker.run(jobFolder: URL(fileURLWithPath: CommandLine.arguments[2]), runners: VoxelModule.jobRunners))
