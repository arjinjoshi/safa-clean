import Foundation

/// Where the app keeps its history, its undo list and the Never Delete list.
public enum SupportFolder {
    static let name = "SafaClean"
    /// The name in version 1.1 and earlier, when the app was called Clean My App.
    static let oldName = "CleanMyApp"

    /// Moves the folder from an earlier version to its new name, once. If that fails, the old folder
    /// stays in use: starting over would quietly drop the Never Delete list.
    public static func locate(home: String) -> URL {
        let parent = URL(fileURLWithPath: home + "/Library/Application Support")
        let new = parent.appendingPathComponent(name), old = parent.appendingPathComponent(oldName)
        guard access(new.path, F_OK) != 0, access(old.path, F_OK) == 0 else { return new }
        do { try FileManager.default.moveItem(at: old, to: new) } catch { return old }
        return new
    }
}
