// Checks the version compare in Updater.swift. Run by package-app.sh:
// swiftc -parse-as-library <Updater.swift> Scripts/UpdaterCheck.swift
@main
struct UpdaterCheck {
    static func main() {
        let newer: [(String, String)] = [("1.0.1", "1.0"), ("1.0.10", "1.0.9"), ("1.1", "1.0.9"), ("2", "1.9.9")]
        let notNewer: [(String, String)] = [("1.0", "1.0"), ("1.0", "1.0.0"), ("1.0.9", "1.0.10"), ("0.9.7", "1.0")]
        for (a, b) in newer { precondition(Updater.isNewer(a, than: b), "\(a) > \(b)") }
        for (a, b) in notNewer { precondition(!Updater.isNewer(a, than: b), "\(a) <= \(b)") }
        print("updater checks passed")
    }
}
