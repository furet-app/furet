//! `furet.icon`: the Finder icon of a file (NSWorkspace), replaced by its
//! QuickLook thumbnail when `thumbnail` is set and one exists.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use block2::RcBlock;
use dispatch2::{DispatchQueue, MainThreadBound};
use nsh_platform_macos::{ComponentContext, NativeComponent};
use objc2::rc::Retained;
use objc2::{AnyThread, MainThreadMarker};
use objc2_app_kit::{NSImage, NSImageScaling, NSImageView, NSView, NSWorkspace};
use objc2_core_foundation::CGSize;
use objc2_foundation::{NSError, NSRect, NSString, NSURL};
use objc2_quick_look_thumbnailing::{
    QLThumbnailGenerationRequest, QLThumbnailGenerationRequestRepresentationTypes, QLThumbnailGenerator,
    QLThumbnailRepresentation,
};
use serde_json::Value;

pub(crate) struct Icon {
    view: Retained<NSImageView>,
    path: Option<String>,
    thumbnail: bool,
    size: f64,
    /// Bumped on every new path, so a late thumbnail of a recycled row is dropped.
    generation: Arc<AtomicU64>,
}

impl Icon {
    pub(crate) fn new(_cx: ComponentContext) -> Self {
        let mtm = MainThreadMarker::new().expect("components are made on the main thread");
        let view = NSImageView::initWithFrame(mtm.alloc(), NSRect::ZERO);
        view.setImageScaling(NSImageScaling::ScaleProportionallyUpOrDown);
        view.setEditable(false);
        Self { view, path: None, thumbnail: false, size: 16.0, generation: Arc::default() }
    }

    fn load(&mut self) {
        let generation = self.generation.fetch_add(1, Ordering::Relaxed) + 1;
        let Some(path) = self.path.clone() else {
            self.view.setImage(None);
            return;
        };
        let icon = NSWorkspace::sharedWorkspace().iconForFile(&NSString::from_str(&path));
        self.view.setImage(Some(&icon));
        if self.thumbnail {
            self.request_thumbnail(&path, generation);
        }
    }

    fn request_thumbnail(&self, path: &str, generation: u64) {
        let mtm = MainThreadMarker::new().unwrap();
        let url = NSURL::fileURLWithPath(&NSString::from_str(path));
        let scale = self.view.window().map_or(2.0, |w| w.backingScaleFactor());
        let request = unsafe {
            QLThumbnailGenerationRequest::initWithFileAtURL_size_scale_representationTypes(
                QLThumbnailGenerationRequest::alloc(),
                &url,
                CGSize { width: self.size, height: self.size },
                scale,
                QLThumbnailGenerationRequestRepresentationTypes::Thumbnail,
            )
        };
        // Finder's look: a page with its border and curl, visible even for a blank document.
        unsafe { request.setIconMode(true) };
        let target = Arc::new(MainThreadBound::new(self.view.clone(), mtm));
        let current = self.generation.clone();
        let block = RcBlock::new(move |rep: *mut QLThumbnailRepresentation, _error: *mut NSError| {
            let Some(rep) = (unsafe { rep.as_ref() }) else { return };
            let image = SendImage(unsafe { rep.NSImage() });
            let target = target.clone();
            let current = current.clone();
            DispatchQueue::main().exec_async(move || {
                let image = image;
                if current.load(Ordering::Relaxed) == generation {
                    let mtm = MainThreadMarker::new().unwrap();
                    target.get(mtm).setImage(Some(&image.0));
                }
            });
        });
        unsafe {
            QLThumbnailGenerator::sharedGenerator().generateBestRepresentationForRequest_completionHandler(&request, &block);
        }
    }
}

/// An NSImage handed from QuickLook's queue to the main thread, which alone uses it after.
struct SendImage(Retained<NSImage>);
unsafe impl Send for SendImage {}

impl NativeComponent for Icon {
    fn view(&self) -> Retained<NSView> {
        Retained::into_super(Retained::into_super(self.view.clone()))
    }

    fn set_prop(&mut self, name: &str, value: Option<&Value>) {
        match name {
            "path" => {
                self.path = value.and_then(Value::as_str).map(str::to_owned);
                self.load();
            }
            "thumbnail" => {
                self.thumbnail = value.and_then(Value::as_bool).unwrap_or(false);
                self.load();
            }
            "size" => self.size = value.and_then(Value::as_f64).unwrap_or(16.0),
            _ => {}
        }
    }
}
