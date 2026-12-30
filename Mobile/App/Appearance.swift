import SwiftUI

enum Appearance {
    static func color(_ value:String) -> Color {
        switch value {
        case "indigo": return .indigo
        case "purple": return .purple
        case "teal": return .teal
        case "pink": return .pink
        default: return .blue
        }
    }
}

struct AppearanceSettings:View {
    @AppStorage("appearance") private var theme = "system"
    @AppStorage("accent") private var accent = "blue"
    @AppStorage("feedback") private var feedback = "on"
    var body:some View {
        Section(AppLanguage.choose("Оформление","Оформлення","Appearance")) {
            Picker(AppLanguage.choose("Тема","Тема","Theme"),selection:$theme) {
                Text(AppLanguage.choose("Как на iPhone","Як на iPhone","Match iPhone")).tag("system")
                Text(AppLanguage.choose("Светлая","Світла","Light")).tag("light")
                Text(AppLanguage.choose("Тёмная","Темна","Dark")).tag("dark")
                Text("OLED").tag("oled")
            }
            HStack {
                ForEach(Backup.allowed["accent"] ?? [],id:\.self) { value in
                    Button { accent = value } label: {
                        Circle().fill(Appearance.color(value)).frame(width:32,height:32)
                            .overlay { if accent == value { Image(systemName:"checkmark").bold().foregroundStyle(.white) } }
                            .frame(maxWidth:.infinity,minHeight:44)
                    }.buttonStyle(.borderless).accessibilityLabel(value)
                }
            }
            Toggle(AppLanguage.choose("Тактильный отклик","Тактильний відгук","Haptic feedback"),isOn:Binding(get:{ feedback == "on" },set:{feedback = $0 ? "on":"off"}))
        }
        .sensoryFeedback(.selection,trigger:accent) { _,_ in feedback == "on" }
        .sensoryFeedback(.selection,trigger:theme) { _,_ in feedback == "on" }
    }
}

struct AppStyle:ViewModifier {
    @AppStorage("appearance") private var theme = "system"
    @AppStorage("accent") private var accent = "blue"
    func body(content:Content) -> some View {
        content.accentColor(Appearance.color(accent)).tint(Appearance.color(accent))
            .preferredColorScheme(theme == "system" ? nil : theme == "light" ? .light : .dark)
    }
}
