//! `furet.quicklook`: the system Quick Look panel over the app's selection.
//! Commands: `toggle` and `update`, both `{ paths, index }`. Emits `move`
//! (`{ delta }`) for the up and down arrows the panel gets while it is key,
//! so the app moves its selection as Finder does.
//!
//! The panel looks for its controller along the responder chain; nsh owns
//! the views and the window, so the controller methods are added to the
//! application object, which ends every chain.

use std::cell::RefCell;
use std::ffi::CStr;

use nsh_platform_macos::{ComponentContext, NativeComponent};
use objc2::ffi;
use objc2::rc::Retained;
use objc2::runtime::{AnyClass, AnyObject, Bool, Imp, NSObjectProtocol, ProtocolObject, Sel};
use objc2::{define_class, msg_send, sel, DefinedClass, MainThreadMarker, MainThreadOnly};
use objc2_app_kit::{NSApplication, NSEvent, NSEventType, NSView, NSWindowDelegate};
use objc2_foundation::{NSInteger, NSObject, NSRect, NSString, NSURL};
use objc2_quick_look_ui::{QLPreviewItem, QLPreviewPanel, QLPreviewPanelDataSource, QLPreviewPanelDelegate};
use serde_json::{json, Value};

pub(crate) struct SourceIvars {
    cx: ComponentContext,
    items: RefCell<Vec<Retained<NSURL>>>,
    index: std::cell::Cell<usize>,
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "FuretPreviewSource"]
    #[ivars = SourceIvars]
    pub(crate) struct PreviewSource;

    unsafe impl NSObjectProtocol for PreviewSource {}

    unsafe impl QLPreviewPanelDataSource for PreviewSource {
        #[unsafe(method(numberOfPreviewItemsInPreviewPanel:))]
        fn number_of_items(&self, _panel: Option<&QLPreviewPanel>) -> NSInteger {
            self.ivars().items.borrow().len() as NSInteger
        }

        #[unsafe(method(previewPanel:previewItemAtIndex:))]
        fn item_at(&self, _panel: Option<&QLPreviewPanel>, index: NSInteger) -> *mut ProtocolObject<dyn QLPreviewItem> {
            // +0: the URL stays alive in `items` until the next command.
            self.ivars().items.borrow().get(index as usize).map_or(std::ptr::null_mut(), |url| {
                ProtocolObject::<dyn QLPreviewItem>::from_ref(&**url) as *const _ as *mut _
            })
        }
    }

    unsafe impl NSWindowDelegate for PreviewSource {}

    unsafe impl QLPreviewPanelDelegate for PreviewSource {
        #[unsafe(method(previewPanel:handleEvent:))]
        fn handle_event(&self, _panel: Option<&QLPreviewPanel>, event: Option<&NSEvent>) -> bool {
            self.forward_arrow(event)
        }
    }
);

impl PreviewSource {
    fn forward_arrow(&self, event: Option<&NSEvent>) -> bool {
        let Some(event) = event.filter(|e| e.r#type() == NSEventType::KeyDown) else { return false };
        // NSUpArrowFunctionKey / NSDownArrowFunctionKey.
        let delta = match event.charactersIgnoringModifiers().map(|c| c.to_string()).as_deref() {
            Some("\u{F700}") => -1,
            Some("\u{F701}") => 1,
            _ => return false,
        };
        self.ivars().cx.emit("move", json!({ "delta": delta }));
        true
    }
}

thread_local! {
    /// The source of the component that opened the panel last.
    static CURRENT: RefCell<Option<Retained<PreviewSource>>> = const { RefCell::new(None) };
}

pub(crate) struct QuickLook {
    view: Retained<NSView>,
    source: Retained<PreviewSource>,
}

impl QuickLook {
    pub(crate) fn new(cx: ComponentContext) -> Self {
        let mtm = MainThreadMarker::new().expect("components are made on the main thread");
        install_controller(mtm);
        let source = PreviewSource::alloc(mtm).set_ivars(SourceIvars {
            cx,
            items: RefCell::default(),
            index: Default::default(),
        });
        let source: Retained<PreviewSource> = unsafe { msg_send![super(source), init] };
        Self { view: NSView::initWithFrame(mtm.alloc(), NSRect::ZERO), source }
    }

    fn set_items(&self, args: &Value) {
        let items = args["paths"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(|p| NSURL::fileURLWithPath(&NSString::from_str(p)))
            .collect();
        *self.source.ivars().items.borrow_mut() = items;
        self.source.ivars().index.set(args["index"].as_u64().unwrap_or(0) as usize);
    }
}

impl NativeComponent for QuickLook {
    fn view(&self) -> Retained<NSView> {
        self.view.clone()
    }

    fn set_prop(&mut self, _name: &str, _value: Option<&Value>) {}

    fn command(&mut self, name: &str, args: &Value) {
        let mtm = MainThreadMarker::new().unwrap();
        let Some(panel) = (unsafe { QLPreviewPanel::sharedPreviewPanel(mtm) }) else { return };
        self.set_items(args);
        CURRENT.with_borrow_mut(|c| *c = Some(self.source.clone()));
        let open = panel.isVisible();
        match name {
            "toggle" if open => panel.orderOut(None),
            "toggle" => panel.makeKeyAndOrderFront(None),
            "update" if open => unsafe {
                panel.reloadData();
                panel.setCurrentPreviewItemIndex(self.source.ivars().index.get() as NSInteger);
            },
            _ => {}
        }
    }
}

extern "C-unwind" fn accepts_control(_this: &AnyObject, _sel: Sel, _panel: Option<&QLPreviewPanel>) -> Bool {
    Bool::new(CURRENT.with_borrow(Option::is_some))
}

extern "C-unwind" fn begin_control(_this: &AnyObject, _sel: Sel, panel: Option<&QLPreviewPanel>) {
    let Some(panel) = panel else { return };
    CURRENT.with_borrow(|source| {
        let Some(source) = source else { return };
        unsafe {
            panel.setDataSource(Some(ProtocolObject::from_ref(&**source)));
            panel.setDelegate(Some(source as &AnyObject));
            panel.setCurrentPreviewItemIndex(source.ivars().index.get() as NSInteger);
        }
    });
}

extern "C-unwind" fn end_control(_this: &AnyObject, _sel: Sel, panel: Option<&QLPreviewPanel>) {
    if let Some(panel) = panel {
        unsafe {
            panel.setDataSource(None);
            panel.setDelegate(None);
        }
    }
}

fn install_controller(mtm: MainThreadMarker) {
    thread_local!(static DONE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) });
    if DONE.replace(true) {
        return;
    }
    let app = NSApplication::sharedApplication(mtm);
    let class = unsafe { ffi::object_getClass(&*app as *const NSApplication as *const AnyObject) } as *mut AnyClass;
    type Accepts = extern "C-unwind" fn(&AnyObject, Sel, Option<&QLPreviewPanel>) -> Bool;
    type Control = extern "C-unwind" fn(&AnyObject, Sel, Option<&QLPreviewPanel>);
    // SAFETY: the IMPs are called with the argument types their encodings declare.
    let methods: [(Sel, Imp, &CStr); 3] = unsafe {
        [
            (sel!(acceptsPreviewPanelControl:), std::mem::transmute::<Accepts, Imp>(accepts_control), c"B@:@"),
            (sel!(beginPreviewPanelControl:), std::mem::transmute::<Control, Imp>(begin_control), c"v@:@"),
            (sel!(endPreviewPanelControl:), std::mem::transmute::<Control, Imp>(end_control), c"v@:@"),
        ]
    };
    for (sel, imp, types) in methods {
        unsafe { ffi::class_addMethod(class, sel, imp, types.as_ptr()) };
    }
}
