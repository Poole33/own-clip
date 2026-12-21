import AppKit
import SwiftUI

private let reorderItemIdentifier = NSUserInterfaceItemIdentifier("OwnClipCollectionItem")
private let reorderPasteboardType = NSPasteboard.PasteboardType("local.ownclip.collection-reorder")

private final class CollectionItemView: NSView {
    weak var item: HostedCollectionItem?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let collection = item?.collectionView { collection.mouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        if let collection = item?.collectionView { collection.mouseDragged(with: event) }
        else { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if let collection = item?.collectionView { collection.mouseUp(with: event) }
        else { super.mouseUp(with: event) }
    }
}

private final class CollectionControlMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct CollectionControlRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> CollectionControlMarker { CollectionControlMarker(frame: .zero) }
    func updateNSView(_ view: CollectionControlMarker, context: Context) {}
}

extension View {
    // Embedded buttons and text fields keep their own mouse handling inside a collection item.
    func collectionControl() -> some View { background { CollectionControlRegion().accessibilityHidden(true) } }
}

private final class HostedCollectionItem: NSCollectionViewItem {
    private var host: NSHostingView<AnyView>?
    private var dragImage: NSImage?
    private var isDragging = false
    var itemID: AnyHashable?
    var itemIndex = -1

    override func loadView() {
        let wrapper = CollectionItemView(frame: .zero)
        wrapper.item = self
        wrapper.wantsLayer = true
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        wrapper.addSubview(host)
        view = wrapper
        self.host = host
    }

    func configure<Content: View>(id: AnyHashable, index: Int, content: Content, draggingImage: NSImage?) {
        _ = view
        if itemID != id { dragImage = nil }
        itemID = id
        itemIndex = index
        host?.rootView = AnyView(content.id(id))
        setDraggingImage(draggingImage)
    }

    func setDraggingImage(_ image: NSImage?) {
        if let image { dragImage = image }
        else if isDragging { dragImage = nil }
        isDragging = image != nil
        host?.alphaValue = isDragging ? 0 : 1
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        itemID = nil
        itemIndex = -1
        dragImage = nil
        setDraggingImage(nil)
    }

    func captureDragImage() -> NSImage? {
        // The hosted content is hidden during the drag. Keep its original image intact.
        guard !isDragging else { return dragImage }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard !view.bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        dragImage = image
        return image
    }

    func containsControl(at point: NSPoint, in collection: NSCollectionView) -> Bool {
        func containsMarker(_ view: NSView) -> Bool {
            if view is CollectionControlMarker, !view.isHiddenOrHasHiddenAncestor,
               view.bounds.contains(view.convert(point, from: collection)) { return true }
            return view.subviews.contains(where: containsMarker)
        }
        return containsMarker(view)
    }

    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let dragImage = dragImage ?? captureDragImage() else { return super.draggingImageComponents }
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = dragImage
        component.frame = NSRect(origin: .zero, size: view.bounds.size)
        return [component]
    }
}

private final class ReorderFlowLayout: NSCollectionViewFlowLayout {
    override var collectionViewContentSize: NSSize {
        let natural = super.collectionViewContentSize
        guard let viewport = collectionView?.enclosingScrollView?.contentSize else { return natural }
        return NSSize(width: max(natural.width, viewport.width), height: max(natural.height, viewport.height))
    }

    override func layoutAttributesForDropTarget(at point: NSPoint) -> NSCollectionViewLayoutAttributes? {
        if let attributes = super.layoutAttributesForDropTarget(at: point) { return attributes }
        guard let collectionView, collectionView.bounds.contains(point) else { return nil }
        let count = collectionView.numberOfItems(inSection: 0)
        guard count > 0 else { return nil }
        let horizontal = scrollDirection == .horizontal
        let offset = horizontal ? point.x - sectionInset.left : point.y - sectionInset.top
        let extent = horizontal ? itemSize.width : itemSize.height
        let index = min(count - 1, max(0, Int(offset / max(1, extent + minimumLineSpacing))))
        return layoutAttributesForItem(at: IndexPath(item: index, section: 0))
    }
}

private final class NativeReorderView: NSCollectionView {
    var dragExited: (() -> Void)?
    var clicked: ((IndexPath, CGPoint) -> Void)?
    private var pendingClick: (path: IndexPath, location: CGPoint)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let event = NSApp.currentEvent
        guard event?.type != .rightMouseDown,
              !(event?.modifierFlags.contains(.control) == true && event?.type == .leftMouseDown) else { return hit }
        let local = convert(point, from: superview)
        // Keep the item's native view in the hit-test result. AppKit also calls hitTest internally
        // when identifying an item for selection and dragging.
        var ancestor: NSView? = hit
        while let view = ancestor, view !== self {
            if let wrapper = view as? CollectionItemView, let item = wrapper.item {
                return item.containsControl(at: local, in: self) ? hit : wrapper
            }
            ancestor = view.superview
        }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        pendingClick = path.map { ($0, event.locationInWindow) }
        super.mouseDown(with: event)
        if NSEvent.pressedMouseButtons & 1 == 0 { finishClick() }
    }

    override func mouseDragged(with event: NSEvent) {
        if let pendingClick, hypot(event.locationInWindow.x - pendingClick.location.x,
                                   event.locationInWindow.y - pendingClick.location.y) > 5 {
            cancelPendingClick()
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishClick()
    }

    private func finishClick() {
        guard let click = pendingClick else { return }
        cancelPendingClick()
        clicked?(click.path, click.location)
    }

    func cancelPendingClick() { pendingClick = nil }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        dragExited?()
    }
}

final class ReorderCollectionScrollView: NSScrollView {
    var horizontal = false
    var viewportChanged: ((CGSize) -> Void)?
    private var lastViewport = CGSize.zero

    // The collection layout can request a horizontal scroller again after updating.
    override var hasHorizontalScroller: Bool {
        get { super.hasHorizontalScroller }
        set { super.hasHorizontalScroller = false }
    }

    override func layout() {
        super.layout()
        let viewport = contentSize
        if viewport != lastViewport {
            lastViewport = viewport
            viewportChanged?(viewport)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if horizontal, let distance = HistoryWheel.horizontalDistance(for: event),
           contentView.documentRect.width > contentView.bounds.width {
            let bounds = contentView.constrainBoundsRect(contentView.bounds.offsetBy(dx: -distance, dy: 0))
            contentView.scroll(to: bounds.origin)
            reflectScrolledClipView(contentView)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

struct ReorderableCollection<Item: Identifiable, Content: View>: NSViewRepresentable {
    let items: [Item]
    var axis: Axis = .vertical
    var itemWidth: CGFloat = 210
    let itemHeight: CGFloat
    let spacing: CGFloat
    var insets = EdgeInsets()
    var isEnabled = true
    var selectedID: Item.ID? = nil
    var scrollReset = 0
    var reorderRevision = 0
    var onSelect: ((Item.ID) -> Void)? = nil
    var onClick: ((Item, CGPoint) -> Void)? = nil
    let onMove: ([Item.ID]) -> Bool
    @ViewBuilder let content: (Int, Item, Bool) -> Content
    @Environment(\.locale) private var locale

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> ReorderCollectionScrollView {
        let scroll = ReorderCollectionScrollView(frame: .zero)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true

        let collection = NativeReorderView(frame: .zero)
        collection.backgroundColors = [.clear]
        collection.isSelectable = true
        collection.allowsEmptySelection = true
        collection.allowsMultipleSelection = false
        let layout = ReorderFlowLayout()
        layout.minimumInteritemSpacing = 0
        collection.collectionViewLayout = layout
        collection.register(HostedCollectionItem.self, forItemWithIdentifier: reorderItemIdentifier)
        collection.registerForDraggedTypes([reorderPasteboardType])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        collection.setDraggingSourceOperationMask([], forLocal: false)
        collection.dataSource = context.coordinator
        collection.delegate = context.coordinator
        scroll.documentView = collection
        context.coordinator.attach(collection, scroll: scroll)
        return scroll
    }

    func updateNSView(_ view: ReorderCollectionScrollView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ view: ReorderCollectionScrollView, coordinator: Coordinator) {
        view.viewportChanged = nil
        (view.documentView as? NSCollectionView)?.dataSource = nil
        (view.documentView as? NSCollectionView)?.delegate = nil
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        private struct Drag {
            let id: Item.ID
            let original: [Item.ID]
            let grabOffset: CGFloat
            var accepted = false
            var invalidated = false
        }

        private var parent: ReorderableCollection
        private var displayed: [Item]
        private var selectedID: Item.ID?
        private weak var collection: NativeReorderView?
        private weak var scroll: ReorderCollectionScrollView?
        private var drag: Drag?
        private var preparedDragImage: NSImage?
        private var pendingOrder: (original: [Item.ID], ordered: [Item.ID])?
        private var syncingSelection = false

        init(parent: ReorderableCollection) {
            self.parent = parent
            displayed = parent.items
            selectedID = parent.selectedID
        }

        fileprivate func attach(_ collection: NativeReorderView, scroll: ReorderCollectionScrollView) {
            self.collection = collection
            self.scroll = scroll
            collection.dragExited = { [weak self] in self?.restorePreview() }
            collection.clicked = { [weak self] path, location in
                guard let self, displayed.indices.contains(path.item) else { return }
                parent.onClick?(displayed[path.item], location)
            }
            scroll.viewportChanged = { [weak self] _ in self?.configureLayout() }
            configureLayout()
            collection.reloadData()
            synchronizeSelection()
        }

        fileprivate func update(_ updated: ReorderableCollection) {
            let previous = parent
            parent = updated
            configureLayout()
            let ids = updated.items.map(\.id)
            if let active = drag {
                if !active.accepted && (ids != active.original || !updated.isEnabled || previous.scrollReset != updated.scrollReset) {
                    drag?.invalidated = true
                }
                if let reordered = ItemOrder.replacing(updated.items, with: displayed.map(\.id), id: { $0.id }),
                   reordered.count == displayed.count {
                    displayed = reordered
                    refreshVisibleItems()
                }
                return
            }
            selectedID = updated.selectedID
            applyItems()
            synchronizeSelection()
            if previous.axis != updated.axis || previous.scrollReset != updated.scrollReset {
                scrollToStart()
            } else if previous.reorderRevision == updated.reorderRevision, previous.selectedID != updated.selectedID,
                      let target = updated.selectedID {
                scrollTo(target)
            }
        }

        private func configureLayout() {
            guard let collection, let scroll, let layout = collection.collectionViewLayout as? ReorderFlowLayout else { return }
            let horizontal = parent.axis == .horizontal
            let direction: NSCollectionView.ScrollDirection = horizontal ? .horizontal : .vertical
            let width = horizontal ? parent.itemWidth : max(1, scroll.contentSize.width - parent.insets.leading - parent.insets.trailing)
            let inset = NSEdgeInsets(top: parent.insets.top, left: parent.insets.leading,
                                     bottom: parent.insets.bottom, right: parent.insets.trailing)
            let size = NSSize(width: width, height: parent.itemHeight)
            scroll.horizontal = horizontal
            scroll.hasVerticalScroller = !horizontal
            collection.autoresizingMask = horizontal ? [.height] : [.width]
            if layout.scrollDirection != direction { layout.scrollDirection = direction }
            if layout.itemSize != size { layout.itemSize = size }
            if layout.minimumLineSpacing != parent.spacing { layout.minimumLineSpacing = parent.spacing }
            let old = layout.sectionInset
            if old.top != inset.top || old.left != inset.left || old.bottom != inset.bottom || old.right != inset.right {
                layout.sectionInset = inset
            }
        }

        private func applyItems() {
            guard let collection else { return }
            let original = displayed.map(\.id)
            if let pendingOrder, parent.items.map(\.id) == pendingOrder.original,
               let ordered = ItemOrder.replacing(parent.items, with: pendingOrder.ordered, id: { $0.id }) {
                displayed = ordered
            } else {
                pendingOrder = nil
                displayed = parent.items
            }
            if original != displayed.map(\.id) {
                let origin = scroll?.contentView.bounds.origin ?? .zero
                collection.reloadData()
                collection.layoutSubtreeIfNeeded()
                if let scroll {
                    let clip = scroll.contentView
                    let bounds = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
                    clip.scroll(to: bounds.origin)
                    scroll.reflectScrolledClipView(clip)
                }
            } else {
                refreshVisibleItems()
            }
        }

        private func configure(_ hosted: HostedCollectionItem, at index: Int) {
            guard displayed.indices.contains(index) else { return }
            let item = displayed[index]
            let selected = item.id == selectedID
            hosted.configure(id: AnyHashable(item.id), index: index,
                             content: parent.content(index, item, selected).environment(\.locale, parent.locale),
                             draggingImage: drag?.id == item.id ? preparedDragImage : nil)
        }

        private func refreshVisibleItems(indicesOnly: Bool = false) {
            guard let collection else { return }
            let indices = Dictionary(uniqueKeysWithValues: displayed.enumerated().map { (AnyHashable($0.element.id), $0.offset) })
            for case let item as HostedCollectionItem in collection.visibleItems() {
                guard let id = item.itemID, let index = indices[id] else { continue }
                if !indicesOnly || index != item.itemIndex { configure(item, at: index) }
            }
        }

        private func synchronizeSelection() {
            guard let collection else { return }
            let index = selectedID.flatMap { id in displayed.firstIndex { $0.id == id } }
            let selected = Set(index.map { [IndexPath(item: $0, section: 0)] } ?? [])
            guard collection.selectionIndexPaths != selected else { return }
            syncingSelection = true
            collection.selectionIndexPaths = selected
            syncingSelection = false
        }

        private func scrollToStart() {
            guard let scroll else { return }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private func scrollTo(_ id: Item.ID) {
            guard let collection, let index = displayed.firstIndex(where: { $0.id == id }) else { return }
            if index == 0, parent.axis == .horizontal { scrollToStart(); return }
            collection.scrollToItems(at: [IndexPath(item: index, section: 0)],
                                     scrollPosition: parent.axis == .horizontal ? .nearestVerticalEdge : .nearestHorizontalEdge)
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { displayed.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: reorderItemIdentifier, for: indexPath)
            if let hosted = item as? HostedCollectionItem { configure(hosted, at: indexPath.item) }
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            guard !syncingSelection, drag == nil, let index = indexPaths.first?.item, displayed.indices.contains(index) else { return }
            selectedID = displayed[index].id
            parent.onSelect?(displayed[index].id)
            refreshVisibleItems()
        }

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
            parent.isEnabled && displayed.count > 1 && indexPaths.count == 1
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
            guard parent.isEnabled, displayed.indices.contains(indexPath.item) else { return nil }
            preparedDragImage = (collectionView.item(at: indexPath) as? HostedCollectionItem)?.captureDragImage()
            guard preparedDragImage != nil else { return nil }
            let item = NSPasteboardItem()
            item.setString(UUID().uuidString, forType: reorderPasteboardType)
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            guard let path = indexPaths.first, displayed.indices.contains(path.item),
                  let window = collectionView.window, let attributes = collectionView.layoutAttributesForItem(at: path) else { return }
            let point = collectionView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            let offset = parent.axis == .horizontal ? attributes.frame.midX - point.x : attributes.frame.midY - point.y
            drag = Drag(id: displayed[path.item].id, original: displayed.map(\.id), grabOffset: offset)
            (collectionView as? NativeReorderView)?.cancelPendingClick()
            session.animatesToStartingPositionsOnCancelOrFail = true
            let hosted = collectionView.item(at: path) as? HostedCollectionItem
            if let image = preparedDragImage {
                // Retain the complete preview in the native session, independently of cell updates and reuse.
                session.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                    item.setDraggingFrame(item.draggingFrame, contents: image)
                }
                hosted?.setDraggingImage(image)
            }
        }

        private func targetIndex(at point: NSPoint, in collectionView: NSCollectionView) -> Int? {
            guard let active = drag, let layout = collectionView.collectionViewLayout as? ReorderFlowLayout,
                  !displayed.isEmpty else { return nil }
            let horizontal = parent.axis == .horizontal
            let center = (horizontal ? point.x : point.y) + active.grabOffset
            let leading = horizontal ? layout.sectionInset.left : layout.sectionInset.top
            let extent = horizontal ? layout.itemSize.width : layout.itemSize.height
            return ItemOrder.targetIndex(at: center, leading: leading, extent: extent,
                                         spacing: layout.minimumLineSpacing, count: displayed.count)
        }

        private func movePreview(to target: Int) {
            guard let collection, let active = drag, displayed.indices.contains(target),
                  let source = displayed.firstIndex(where: { $0.id == active.id }), source != target else { return }
            let item = displayed.remove(at: source)
            displayed.insert(item, at: target)
            collection.moveItem(at: IndexPath(item: source, section: 0), to: IndexPath(item: target, section: 0))
            refreshVisibleItems(indicesOnly: true)
        }

        private func restorePreview() {
            guard let active = drag, !active.accepted, let target = active.original.firstIndex(of: active.id) else { return }
            movePreview(to: target)
        }

        func collectionView(_ collectionView: NSCollectionView, updateDraggingItemsForDrag draggingInfo: any NSDraggingInfo) {
            guard drag != nil, draggingInfo.draggingSource as? NSCollectionView === collectionView,
                  let image = preparedDragImage else { return }
            draggingInfo.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                item.setDraggingFrame(item.draggingFrame, contents: image)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: any NSDraggingInfo,
                            proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            guard let active = drag, !active.invalidated, draggingInfo.draggingSource as? NSCollectionView === collectionView,
                  let target = targetIndex(at: collectionView.convert(draggingInfo.draggingLocation, from: nil), in: collectionView) else { return [] }
            movePreview(to: target)
            proposedIndexPath.pointee = IndexPath(item: target, section: 0) as NSIndexPath
            dropOperation.pointee = .on
            draggingInfo.animatesToDestination = true
            draggingInfo.numberOfValidItemsForDrop = 1
            return .move
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: any NSDraggingInfo,
                            indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            guard let active = drag, !active.invalidated, draggingInfo.draggingSource as? NSCollectionView === collectionView,
                  let index = displayed.firstIndex(where: { $0.id == active.id }) else { return false }
            let ordered = displayed.map(\.id)
            drag?.accepted = true
            if ordered != active.original {
                pendingOrder = (active.original, ordered)
                guard parent.onMove(ordered) else { drag?.accepted = false; pendingOrder = nil; return false }
            }
            if let attributes = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)),
               let image = preparedDragImage {
                draggingInfo.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                    item.setDraggingFrame(attributes.frame, contents: image)
                }
            }
            return true
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            if drag?.accepted != true { restorePreview(); pendingOrder = nil }
            drag = nil
            preparedDragImage = nil
            applyItems()
            synchronizeSelection()
        }
    }
}
