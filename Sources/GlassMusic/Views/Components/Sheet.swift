import SwiftUI

/// Shared frame for sheets: title, contents, and the current ink.
struct SheetFrame<Actions: View, Content: View>: View {
    let title: String
    var width: CGFloat = 480
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    private let inkStore = InkStore.shared

    init(_ title: String, width: CGFloat = 480, @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.width = width
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        let ink = self.inkStore.current(self.scheme)
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(self.title).font(.display(34)).lineLimit(1)
                Spacer()
                self.actions
            }
            self.content
        }
        .font(.system(size: 13))
        .padding(26)
        .frame(width: self.width)
        .background(ink.ground)
        .page(ink)
        .environment(\.isOnGlass, true)
    }
}
