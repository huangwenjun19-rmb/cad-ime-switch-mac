import AppKit
import Carbon
struct Source {
    let object: TISInputSource
    let id: String
    let name: String
}
func property(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
}
func sources() -> [Source] {
    let list = TISCreateInputSourceList(nil, false).takeRetainedValue() as NSArray
    return list.compactMap { value in
        let source = value as! TISInputSource
        guard property(source, kTISPropertyInputSourceCategory) == (kTISCategoryKeyboardInputSource as String),
              let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelectCapable),
              CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue()) else { return nil }
        return Source(object: source, id: property(source, kTISPropertyInputSourceID), name: property(source, kTISPropertyLocalizedName))
    }
}
func currentSource() -> Source {
    let s = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    return Source(object: s, id: property(s, kTISPropertyInputSourceID), name: property(s, kTISPropertyLocalizedName))
}
