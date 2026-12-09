import Darwin

/// macOS's malloc keeps the large blocks a process frees for its next ones ("Malloc Large (empty)") and gives them back to
/// the system only when the process ends; `malloc_zone_pressure_relief` does not return them. GenACGT frees large buffers
/// all through a run (a panel's parse, a table, a sorted copy), so it held what it no longer used: 175 MB of PersonC's
/// export start, 1.2 GB in an instance that had run an analysis and an export (8 December 2026; a test program that made
/// and freed large blocks kept 1,179 MB, and 1 MB with the cache off). The app is launched with MallocLargeCache=0
/// (Info.plist's LSEnvironment); its tools are not: bcftools with it took 65 s for a gVCF piece instead of 55, so the
/// variable goes from the app's environment once its malloc has read it, and from every tool's.
public enum MallocLargeCache {
    public static let variable = "MallocLargeCache"

    /// Whether this process was started with the cache off. Read before `keepToThisProcess()`.
    public static var isOffForThisProcess: Bool { getenv(variable).map { String(cString: $0) == "0" } ?? false }

    /// The variable taken out of this process's environment: malloc read it at launch, and what this process starts
    /// (every Process, posix_spawn) inherits the environment without it.
    public static func keepToThisProcess() { unsetenv(variable) }

    /// A tool's environment without the variable, whatever its base.
    public static func forTools(_ environment: [String: String]) -> [String: String] {
        var environment = environment
        environment.removeValue(forKey: variable)
        return environment
    }
}
