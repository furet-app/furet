//! `furet.row`: a transparent view laid over a list row. It owns the row's
//! mouse: it reports presses (`down`), starts a file drag out of the app past
//! a few points of movement, and, for a folder (`dropTarget`), takes drops
//! with the operation Finder would pick (move on the same volume, copy across
//! volumes or with Option), which nsh's own `onFileDrop` cannot express.

use std::cell::{Cell, RefCell};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use nsh_platform_macos::{ComponentContext, NativeComponent};
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObjectProtocol, ProtocolObject};
use objc2::{define_class, msg_send, DefinedClass, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{
    NSDragOperation, NSDraggingContext, NSDraggingDestination, NSDraggingInfo, NSDraggingItem,
    NSDraggingSession, NSDraggingSource, NSEvent, NSEventModifierFlags, NSPasteboardTypeFileURL, NSResponder,
    NSView, NSWorkspace,
};
use objc2_foundation::{NSArray, NSObject, NSPoint, NSRect, NSSize, NSString, NSURL};
use serde_json::{json, Value};

const DRAG_SLOP: f64 = 4.0;
const DRAG_ICON: f64 = 32.0;

pub(crate) struct RowIvars {
    cx: ComponentContext,
    path: RefCell<Option<PathBuf>>,
    drop_target: Cell<bool>,
    down_at: Cell<Option<NSPoint>>,
    dragging: Cell<bool>,
}

define_class!(
    #[unsafe(super(NSView, NSResponder, NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "FuretRowView"]
    #[ivars = RowIvars]
    pub(crate) struct RowView;

    impl RowView {
        #[unsafe(method(isFlipped))]
        fn is_flipped(&self) -> bool {
            true
        }

        #[unsafe(method(acceptsFirstMouse:))]
        fn accepts_first_mouse(&self, _event: Option<&NSEvent>) -> bool {
            true
        }

        #[unsafe(method(mouseDown:))]
        fn mouse_down(&self, event: &NSEvent) {
            let ivars = self.ivars();
            ivars.down_at.set(Some(event.locationInWindow()));
            ivars.dragging.set(false);
            let flags = event.modifierFlags();
            ivars.cx.emit(
                "down",
                json!({
                    "clicks": event.clickCount(),
                    "shift": flags.contains(NSEventModifierFlags::Shift),
                    "cmd": flags.contains(NSEventModifierFlags::Command),
                }),
            );
        }

        #[unsafe(method(mouseDragged:))]
        fn mouse_dragged(&self, event: &NSEvent) {
            let ivars = self.ivars();
            let (Some(start), false) = (ivars.down_at.get(), ivars.dragging.get()) else { return };
            let now = event.locationInWindow();
            if (now.x - start.x).hypot(now.y - start.y) < DRAG_SLOP {
                return;
            }
            let Some(path) = ivars.path.borrow().clone() else { return };
            ivars.dragging.set(true);
            self.begin_drag(&crate::dragged_from(&path), event);
        }

        #[unsafe(method(mouseUp:))]
        fn mouse_up(&self, _event: &NSEvent) {
            self.ivars().down_at.set(None);
        }
    }

    unsafe impl NSObjectProtocol for RowView {}

    unsafe impl NSDraggingSource for RowView {
        #[unsafe(method(draggingSession:sourceOperationMaskForDraggingContext:))]
        fn source_operation_mask(&self, _session: &NSDraggingSession, context: NSDraggingContext) -> NSDragOperation {
            match context {
                NSDraggingContext::OutsideApplication => {
                    NSDragOperation::Copy | NSDragOperation::Move | NSDragOperation::Link | NSDragOperation::Generic
                }
                _ => NSDragOperation::Copy | NSDragOperation::Move | NSDragOperation::Generic,
            }
        }

        #[unsafe(method(draggingSession:endedAtPoint:operation:))]
        fn ended(&self, _session: &NSDraggingSession, _at: NSPoint, operation: NSDragOperation) {
            self.ivars().down_at.set(None);
            self.ivars().cx.emit("dragEnd", json!({ "operation": operation_name(operation) }));
        }
    }

    unsafe impl NSDraggingDestination for RowView {
        #[unsafe(method(draggingEntered:))]
        fn dragging_entered(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> NSDragOperation {
            let operation = self.drop_operation(sender);
            if !operation.is_empty() {
                self.ivars().cx.emit("dropEnter", json!({ "operation": operation_name(operation) }));
            }
            operation
        }

        #[unsafe(method(draggingUpdated:))]
        fn dragging_updated(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> NSDragOperation {
            self.drop_operation(sender)
        }

        #[unsafe(method(draggingExited:))]
        fn dragging_exited(&self, _sender: Option<&ProtocolObject<dyn NSDraggingInfo>>) {
            self.ivars().cx.emit("dropExit", Value::Null);
        }

        #[unsafe(method(performDragOperation:))]
        fn perform_drag_operation(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> bool {
            self.perform_drop(sender)
        }
    }
);

impl RowView {
    fn new(cx: ComponentContext, mtm: MainThreadMarker) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(RowIvars {
            cx,
            path: RefCell::new(None),
            drop_target: Cell::new(false),
            down_at: Cell::new(None),
            dragging: Cell::new(false),
        });
        unsafe { msg_send![super(this), initWithFrame: NSRect::ZERO] }
    }

    fn begin_drag(&self, paths: &[PathBuf], event: &NSEvent) {
        let mtm = self.mtm();
        let workspace = NSWorkspace::sharedWorkspace();
        let at = self.convertPoint_fromView(event.locationInWindow(), None);
        let items: Vec<Retained<NSDraggingItem>> = paths
            .iter()
            .enumerate()
            .map(|(i, path)| {
                let path = NSString::from_str(&path.to_string_lossy());
                let url = NSURL::fileURLWithPath(&path);
                let writer = ProtocolObject::from_retained(url);
                let item = NSDraggingItem::initWithPasteboardWriter(mtm.alloc(), &writer);
                let icon = workspace.iconForFile(&path);
                // Stacked under the pointer, as Finder fans them out.
                let offset = (i.min(8) as f64) * 3.0;
                let frame = NSRect::new(
                    NSPoint::new(at.x - DRAG_ICON / 2.0 + offset, at.y - DRAG_ICON / 2.0 + offset),
                    NSSize::new(DRAG_ICON, DRAG_ICON),
                );
                unsafe { item.setDraggingFrame_contents(frame, Some(&icon as &AnyObject)) };
                item
            })
            .collect();
        let source = ProtocolObject::<dyn NSDraggingSource>::from_ref(self);
        self.beginDraggingSessionWithItems_event_source(&NSArray::from_retained_slice(&items), event, source);
    }

    /// Finder's choice: the modifiers narrow the source's mask (Option: copy,
    /// Command: move), else a move on the same volume and a copy across.
    fn drop_operation(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> NSDragOperation {
        let ivars = self.ivars();
        let Some(target) = ivars.path.borrow().clone().filter(|_| ivars.drop_target.get()) else {
            return NSDragOperation::None;
        };
        let paths = dropped_paths(sender);
        if paths.is_empty() || paths.iter().any(|p| p == &target || target.starts_with(p)) {
            return NSDragOperation::None;
        }
        let mask = sender.draggingSourceOperationMask();
        let flags = NSEvent::modifierFlags_class();
        let same_volume = paths.iter().all(|p| same_volume(p, &target));
        if flags.contains(NSEventModifierFlags::Option) && mask.contains(NSDragOperation::Copy) {
            NSDragOperation::Copy
        } else if mask.contains(NSDragOperation::Move)
            && (same_volume || flags.contains(NSEventModifierFlags::Command))
        {
            NSDragOperation::Move
        } else if mask.contains(NSDragOperation::Copy) {
            NSDragOperation::Copy
        } else if mask.contains(NSDragOperation::Generic) {
            NSDragOperation::Move
        } else {
            NSDragOperation::None
        }
    }

    fn perform_drop(&self, sender: &ProtocolObject<dyn NSDraggingInfo>) -> bool {
        let operation = self.drop_operation(sender);
        let paths: Vec<String> = dropped_paths(sender).iter().map(|p| p.display().to_string()).collect();
        self.ivars().cx.emit("dropExit", Value::Null);
        if operation.is_empty() || paths.is_empty() {
            return false;
        }
        self.ivars().cx.emit("drop", json!({ "paths": paths, "operation": operation_name(operation) }));
        true
    }

    fn set_drop_target(&self, enabled: bool) {
        if self.ivars().drop_target.replace(enabled) == enabled {
            return;
        }
        if enabled {
            let kinds = NSArray::from_slice(&[unsafe { NSPasteboardTypeFileURL }]);
            self.registerForDraggedTypes(&kinds);
        } else {
            self.unregisterDraggedTypes();
        }
    }
}

fn dropped_paths(sender: &ProtocolObject<dyn NSDraggingInfo>) -> Vec<PathBuf> {
    let board = sender.draggingPasteboard();
    let Some(items) = board.pasteboardItems() else { return Vec::new() };
    items
        .iter()
        .filter_map(|item| item.stringForType(unsafe { NSPasteboardTypeFileURL }))
        .filter_map(|uri| NSURL::URLWithString(&uri))
        .filter_map(|url| url.path())
        .map(|path| PathBuf::from(path.to_string()))
        .collect()
}

fn same_volume(a: &Path, b: &Path) -> bool {
    match (std::fs::symlink_metadata(a), std::fs::metadata(b)) {
        (Ok(a), Ok(b)) => a.dev() == b.dev(),
        _ => false,
    }
}

fn operation_name(operation: NSDragOperation) -> &'static str {
    if operation.contains(NSDragOperation::Move) {
        "move"
    } else if operation.contains(NSDragOperation::Copy) {
        "copy"
    } else if operation.contains(NSDragOperation::Link) {
        "link"
    } else if operation.contains(NSDragOperation::Delete) {
        "delete"
    } else if operation.is_empty() {
        "none"
    } else {
        "generic"
    }
}

pub(crate) struct Row {
    view: Retained<RowView>,
}

impl Row {
    pub(crate) fn new(cx: ComponentContext) -> Self {
        let mtm = MainThreadMarker::new().expect("components are made on the main thread");
        Self { view: RowView::new(cx, mtm) }
    }
}

impl NativeComponent for Row {
    fn view(&self) -> Retained<NSView> {
        Retained::into_super(self.view.clone())
    }

    fn set_prop(&mut self, name: &str, value: Option<&Value>) {
        match name {
            "path" => {
                *self.view.ivars().path.borrow_mut() = value.and_then(Value::as_str).map(PathBuf::from);
            }
            "dropTarget" => self.view.set_drop_target(value.and_then(Value::as_bool).unwrap_or(false)),
            _ => {}
        }
    }
}
