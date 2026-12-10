//! Adapter for the Swift document camera built by the iOS packaging target.

use crate::oneshot;
use std::ffi::{CStr, c_char};
use std::path::PathBuf;
use std::sync::Mutex;

/// Why the document camera could not return a PDF.
#[derive(Clone, Copy, Debug)]
pub enum ScanError {
    Unavailable,
    PermissionDenied,
    WriteFailed,
    Failed,
}

type ScanResult = Result<Option<PathBuf>, ScanError>;
static PENDING: Mutex<Option<oneshot::Sender<ScanResult>>> = Mutex::new(None);

#[link(name = "PdfCraftScanner", kind = "static")]
unsafe extern "C" {
    fn pdfcraft_start_scan(completion: extern "C" fn(i32, *const c_char));
}

/// Present the camera asynchronously and return the saved PDF, if scanning completed.
pub async fn scan_pdf() -> ScanResult {
    let (sender, receiver) = oneshot::channel();
    {
        let mut pending = PENDING.lock().map_err(|_| ScanError::Failed)?;
        if pending.is_some() {
            return Err(ScanError::Failed);
        }
        *pending = Some(sender);
    }
    // SAFETY: The static Swift library exports this exact C signature. It dispatches to
    // the main queue and keeps the function pointer until it reports the result.
    unsafe { pdfcraft_start_scan(complete) };
    receiver.await.unwrap_or(Err(ScanError::Failed))
}

extern "C" fn complete(status: i32, path: *const c_char) {
    let Some(sender) = PENDING.lock().ok().and_then(|mut pending| pending.take()) else {
        return;
    };
    let result = match status {
        0 => Ok(None),
        1 if !path.is_null() => {
            // SAFETY: Swift passes a NUL-terminated UTF-8 path from withCString.
            // Copy it before returning to the callback.
            unsafe { CStr::from_ptr(path) }.to_str().map(|s| Some(PathBuf::from(s))).map_err(|_| ScanError::Failed)
        }
        2 => Err(ScanError::Unavailable),
        3 => Err(ScanError::PermissionDenied),
        4 => Err(ScanError::WriteFailed),
        _ => Err(ScanError::Failed),
    };
    let _ = sender.send(result);
}
