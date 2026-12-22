import UIKit

private final class OperatorView: UIView {
    var diagram: OperatorDiagram? { didSet { setNeedsDisplay() } }
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        c.translateBy(x: 0, y: bounds.height)
        c.scaleBy(x: 1, y: -1)
        diagram?.draw(c, in: bounds)
    }
}

/// Renders the shared `LabPanelModel` with UIKit controls. Controls are reused while the panel's structure is
/// unchanged, so VoiceOver focus survives readout updates.
final class LabPanelView: UIStackView {
    var perform: ((LabPanelAction) -> Void)?
    private var structure: [String] = []
    private var itemViews: [String: UIView] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical; spacing = 8
        accessibilityIdentifier = "lab.tools"
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Returns true when the arranged views changed and the HUD should re-measure.
    @discardableResult func apply(_ model: LabPanelModel) -> Bool {
        let rebuilt = model.structure != structure
        if rebuilt { rebuild(model) }
        for section in model.sections { for item in section.items { update(item) } }
        isHidden = model.sections.isEmpty
        return rebuilt
    }

    private func rebuild(_ model: LabPanelModel) {
        for view in arrangedSubviews { removeArrangedSubview(view); view.removeFromSuperview() }
        itemViews = [:]
        structure = model.structure
        for section in model.sections {
            let group = UIStackView(); group.axis = .vertical; group.spacing = 8
            group.accessibilityIdentifier = section.id
            addArrangedSubview(group)
            for item in section.items {
                let view = make(item)
                group.addArrangedSubview(view)
                itemViews[item.id] = view
            }
        }
    }

    private func label(_ style: UIFont.TextStyle) -> UILabel {
        let label = UILabel(); label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true; label.numberOfLines = 0
        return label
    }

    private func button(_ title: String, id: String, accessibilityLabel: String? = nil, action: LabPanelAction) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = .secondarySystemBackground
        configuration.baseForegroundColor = .tintColor
        configuration.cornerStyle = .medium
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        configuration.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration: configuration)
        button.configurationUpdateHandler = { button in
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: button.traitCollection)
                return attributes
            }
        }
        button.setTitle(title, for: .normal)
        button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 0
        button.accessibilityIdentifier = id
        if let accessibilityLabel { button.accessibilityLabel = accessibilityLabel }
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in self?.perform?(action) }, for: .primaryActionTriggered)
        return button
    }

    private func make(_ item: LabPanelItem) -> UIView {
        switch item {
        case .expression(let id,let label,let value):
            let field = UITextField()
            field.text = value; field.placeholder = label; field.borderStyle = .roundedRect
            field.accessibilityIdentifier = id; field.accessibilityLabel = label
            field.autocapitalizationType = .none; field.autocorrectionType = .no
            field.smartDashesType = .no
            field.addAction(UIAction { [weak self,weak field] _ in
                self?.perform?(.edit(id,field?.text ?? ""))
            },for:.editingChanged)
            field.addAction(UIAction { [weak field] _ in field?.resignFirstResponder() },for:.editingDidEndOnExit)
            return field
        case .diagram:
            let view = OperatorView()
            view.backgroundColor = .clear
            view.accessibilityIdentifier = item.id
            view.heightAnchor.constraint(equalToConstant: 150).isActive = true
            return view
        case .heading(let id, _):
            let heading = label(.headline); heading.accessibilityIdentifier = id; heading.accessibilityTraits = .header
            return heading
        case .text(let id, _, let prominent):
            let text = label(prominent ? .subheadline : .caption1); text.accessibilityIdentifier = id
            if prominent { text.font = .preferredFont(forTextStyle: .subheadline).withWeight(.medium) }
            return text
        case .toggle(let id, let title, _, _):
            let name = label(.subheadline); name.text = title
            let toggle = UISwitch(); toggle.accessibilityIdentifier = id; toggle.accessibilityLabel = title
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let toggle else { return }
                self?.perform?(.toggle(id, toggle.isOn))
            }, for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [name, toggle]); row.keepSwitchWhole(toggle)
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            return row
        case .choice(let id, let label, let titles, _, let compact):
            if compact {
                let control = UISegmentedControl(items: titles)
                control.accessibilityIdentifier = id; control.accessibilityLabel = label
                control.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                control.addAction(UIAction { [weak self, weak control] _ in
                    guard let control, control.selectedSegmentIndex >= 0 else { return }
                    self?.perform?(.choose(id, control.selectedSegmentIndex))
                }, for: .valueChanged)
                return control
            }
            let column = UIStackView(); column.axis = .vertical; column.spacing = 6
            column.accessibilityIdentifier = id
            for (index, title) in titles.enumerated() {
                column.addArrangedSubview(button(title, id: "\(id).\(index)", action: .choose(id, index)))
            }
            return column
        case .buttons(let id, let buttons):
            let row = UIStackView(); row.axis = .horizontal; row.spacing = 6; row.distribution = .fillProportionally
            row.accessibilityIdentifier = id
            for spec in buttons {
                row.addArrangedSubview(button(spec.title, id: spec.id, accessibilityLabel: spec.accessibilityLabel, action: .press(spec.id)))
            }
            return row
        case .plot(let id, _, _, _, _):
            let plot = LabPlotView(); plot.accessibilityIdentifier = id
            return plot
        }
    }

    private func update(_ item: LabPanelItem) {
        guard let view = itemViews[item.id] else { return }
        switch item {
        case .expression(_,_,let value):
            if let field = view as? UITextField, field.text != value { field.text = value }
        case .diagram(let diagram): (view as? OperatorView)?.diagram = diagram
        case .heading(_, let text):
            (view as? UILabel)?.text = text
        case .text(_, let text, _):
            guard let label = view as? UILabel, label.text != text else { return }
            label.text = text
        case .toggle(_, _, let on, let enabled):
            guard let toggle = (view as? UIStackView)?.arrangedSubviews.last as? UISwitch else { return }
            if toggle.isOn != on { toggle.setOn(on, animated: false) }
            toggle.isEnabled = enabled
        case .choice(_, _, let titles, let selected, let compact):
            if compact, let control = view as? UISegmentedControl {
                control.selectedSegmentIndex = selected ?? UISegmentedControl.noSegment
            } else if let column = view as? UIStackView {
                for (index, child) in column.arrangedSubviews.enumerated() {
                    guard let button = child as? UIButton, index < titles.count else { continue }
                    button.setTitle((index == selected ? "✓ " : "") + titles[index], for: .normal)
                    button.accessibilityValue = index == selected ? "selected" : nil
                    if index == selected { button.accessibilityTraits.insert(.selected) } else { button.accessibilityTraits.remove(.selected) }
                }
            }
        case .buttons(_, let specs):
            guard let row = view as? UIStackView else { return }
            for (child, spec) in zip(row.arrangedSubviews, specs) {
                guard let button = child as? UIButton else { continue }
                button.isEnabled = spec.enabled
                if button.title(for:.normal) != spec.title { button.setTitle(spec.title,for:.normal) }
            }
        case .plot(_, let title, let xLabels, let series, let summary):
            (view as? LabPlotView)?.show(title: title, xLabels: xLabels, series: series, summary: summary)
        }
    }
}

/// A `.plot` item: title, drawing and legend, read by VoiceOver as one element with the full text alternative.
final class LabPlotView: UIStackView {
    private let title = UILabel()
    private let canvas = PlotCanvas()
    private let legend = UILabel()

    init() {
        super.init(frame: .zero)
        axis = .vertical; spacing = 4
        for label in [title, legend] {
            label.adjustsFontForContentSizeCategory = true; label.numberOfLines = 0
        }
        title.font = .preferredFont(forTextStyle: .caption1).withWeight(.medium)
        legend.font = .preferredFont(forTextStyle: .caption2)
        canvas.backgroundColor = .secondarySystemBackground; canvas.contentMode = .redraw
        canvas.heightAnchor.constraint(equalToConstant: 110).isActive = true
        for view in [title, canvas, legend] { addArrangedSubview(view) }
        isAccessibilityElement = true; accessibilityTraits = .image
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title text: String, xLabels: [String], series: [LabPlotSeries], summary: String) {
        let layout = LabPlotLayout(series: series)
        title.text = text
        let styles = series.map { "\($0.dashed ? "dashed" : "solid") \($0.name)" }.joined(separator: ", ")
        legend.text = "\(styles). Horizontal: \(xLabels.joined(separator: ", ")); vertical range \(layout.range)."
        canvas.series = series; canvas.layout = layout; canvas.setNeedsDisplay()
        accessibilityLabel = text; accessibilityValue = summary
    }

    private final class PlotCanvas: UIView {
        var series: [LabPlotSeries] = []
        var layout: LabPlotLayout?
        override func draw(_ rect: CGRect) {
            guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
            layout.draw(in: context, rect: bounds, series: series, colors: [UIColor.systemBlue.cgColor, UIColor.systemOrange.cgColor],
                        axis: UIColor.secondaryLabel.cgColor, flipped: true)
        }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont { UIFont.systemFont(ofSize: pointSize, weight: weight) }
}

extension UIStackView {
    /// Lays out a label and its switch: a long label wraps instead of squeezing the switch, whose artwork extends 2 pt
    /// past its alignment rectangle.
    func keepSwitchWhole(_ toggle: UISwitch) {
        alignment = .center; spacing = 8
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 2)
        insetsLayoutMarginsFromSafeArea = false
    }
}
