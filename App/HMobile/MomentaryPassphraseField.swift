import HMSDK
import SwiftUI
import HMSDK
import UIKit

/// One UIKit input keeps the text, selection and autofill identity while its mask changes.
struct MomentaryPassphraseField: UIViewRepresentable {
    @Binding var text: String
    var submit: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> HeldPassphraseInput {
        let input = HeldPassphraseInput()
        input.delegate = context.coordinator
        input.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return input
    }
    func updateUIView(_ input: HeldPassphraseInput, context: Context) {
        context.coordinator.parent = self
        input.isEnabled = context.environment.isEnabled
        input.revealButton.isEnabled = context.environment.isEnabled
        if !context.environment.isEnabled { input.conceal() }
        if input.text != text { input.text = text }
    }
    static func dismantleUIView(_ input: HeldPassphraseInput, coordinator: Coordinator) { input.conceal() }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: MomentaryPassphraseField
        init(_ parent: MomentaryPassphraseField) { self.parent = parent }
        @objc func changed(_ input: UITextField) { parent.text = input.text ?? "" }
        func textFieldShouldReturn(_ input: UITextField) -> Bool {
            (input as? HeldPassphraseInput)?.conceal()
            parent.submit(); return true
        }
        func textFieldDidEndEditing(_ input: UITextField) { (input as? HeldPassphraseInput)?.conceal() }
    }
}

final class HeldPassphraseInput: UITextField {
    let revealButton = UIButton(type: .system)
    override init(frame: CGRect) {
        super.init(frame: frame)
        placeholder = translated("Passphrase"); accessibilityLabel = translated("Passphrase")
        accessibilityIdentifier = "sign-in-passphrase"
        textContentType = .password; isSecureTextEntry = true
        autocorrectionType = .no; autocapitalizationType = .none
        returnKeyType = .go; font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        revealButton.setImage(UIImage(systemName: "eye"), for: .normal)
        revealButton.accessibilityLabel = translated("Hold to show passphrase")
        revealButton.accessibilityHint = translated("Touch and hold. Release to hide the passphrase.")
        revealButton.accessibilityIdentifier = "sign-in-reveal"
        revealButton.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        revealButton.addTarget(self, action: #selector(show), for: [.touchDown, .touchDragEnter])
        revealButton.addTarget(self, action: #selector(conceal), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        rightView = revealButton; rightViewMode = .always
        NotificationCenter.default.addObserver(self, selector: #selector(conceal), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(conceal), name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit { NotificationCenter.default.removeObserver(self) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width, height: max(44, size.height))
    }
    override func rightViewRect(forBounds bounds: CGRect) -> CGRect {
        CGRect(x: bounds.maxX - 44, y: bounds.midY - 22, width: 44, height: 44)
    }
    override var isEnabled: Bool { didSet { if !isEnabled { conceal() } } }
    @objc func show() { if isEnabled { setMasked(false) } }
    @objc func conceal() { setMasked(true) }
    private func setMasked(_ masked: Bool) {
        guard isSecureTextEntry != masked else { return }
        let selection = selectedTextRange
        let retained = text
        isSecureTextEntry = masked
        // Restoring the text also prevents UIKit clearing a previously secure value on next edit.
        text = retained
        if let selection { selectedTextRange = selection }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { conceal() }
    }
}
