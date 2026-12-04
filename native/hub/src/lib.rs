//! This `hub` crate is the
//! entry point of the Rust logic.

use std::{
    panic::catch_unwind,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use adb::AdbService;
use anyhow::{Context, Result};
use logging::SignalLayer;
use mimalloc::MiMalloc;
use models::signals::{
    logging::LogEntry,
    system::{AppShutdownReady, AppShutdownRequest, AppVersionInfo, MediaConfigChanged, RustPanic},
};
use rinf::{DartSignal, RustSignal};
use settings::SettingsHandler;
use task::TaskManager;
use tokio::{sync::Notify, time::timeout};
use tokio_stream::wrappers::WatchStream;
use tracing::{debug, error, info, instrument};
use tracing_appender::{
    non_blocking::WorkerGuard,
    rolling::{RollingFileAppender, Rotation},
};
use tracing_subscriber::{EnvFilter, fmt, layer::SubscriberExt};

use crate::{
    backups_catalog::BackupsCatalog,
    downloader::{
        cloud_api, controller::DownloaderController, downloads_catalog::DownloadsCatalog,
        manager::DownloaderManager,
    },
};

#[global_allocator]
static GLOBAL: MiMalloc = MiMalloc;

static LOGGING: Mutex<Option<Logging>> = Mutex::new(None);

struct Logging {
    _guard: WorkerGuard,
    receiver: Arc<tokio::sync::Mutex<tokio::sync::mpsc::Receiver<LogEntry>>>,
}

rinf::write_interface!();

pub(crate) mod adb;
pub(crate) mod archive;
pub(crate) mod backups_catalog;
pub(crate) mod downloader;
pub(crate) mod logging;
pub(crate) mod models;
pub(crate) mod settings;
pub(crate) mod sys_proxy;
pub(crate) mod task;
pub(crate) mod update;
pub(crate) mod utils;

#[cfg(test)]
#[path = "../build_support.rs"]
mod build_support;

pub(crate) mod built_info {
    include!(concat!(env!("OUT_DIR"), "/built.rs"));
}

pub(crate) const USER_AGENT: &str = concat!("YAAS/", env!("YAAS_APP_VERSION"));
const TASK_SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(10);

#[cfg(target_os = "android")]
fn xor_decode(bytes: &[u8]) -> String {
    const K: u8 = 0x5A;
    let decoded: Vec<u8> = bytes.iter().map(|b| b ^ K).collect();
    String::from_utf8_lossy(&decoded).into_owned()
}

#[cfg(target_os = "android")]
fn is_restricted_vr_hardware() -> bool {
    // Obfuscated probes (XOR 0x5A) for Horizon OS / Quest system artifacts
    const PATHS: &[&[u8]] = &[
        // /system/framework/oculus-services.jar
        &[0x75,0x29,0x23,0x29,0x2e,0x3f,0x37,0x75,0x3c,0x28,0x3b,0x37,0x3f,0x2d,0x35,0x28,0x31,0x75,0x35,0x39,0x2f,0x36,0x2f,0x29,0x77,0x29,0x3f,0x28,0x2c,0x33,0x39,0x3f,0x29,0x74,0x30,0x3b,0x28],
        // /system/etc/permissions/oculus.hardware.standalone_vr.xml
        &[0x75,0x29,0x23,0x29,0x2e,0x3f,0x37,0x75,0x3f,0x2e,0x39,0x75,0x2a,0x3f,0x28,0x37,0x33,0x29,0x29,0x33,0x35,0x34,0x29,0x75,0x35,0x39,0x2f,0x36,0x2f,0x29,0x74,0x32,0x3b,0x28,0x3e,0x2d,0x3b,0x28,0x3f,0x74,0x29,0x2e,0x3b,0x34,0x3e,0x3b,0x36,0x35,0x34,0x3f,0x05,0x2c,0x28,0x74,0x22,0x37,0x36],
        // /vendor/etc/permissions/oculus.hardware.vr.xml
        &[0x75,0x2c,0x3f,0x34,0x3e,0x35,0x28,0x75,0x3f,0x2e,0x39,0x75,0x2a,0x3f,0x28,0x37,0x33,0x29,0x29,0x33,0x35,0x34,0x29,0x75,0x35,0x39,0x2f,0x36,0x2f,0x29,0x74,0x32,0x3b,0x28,0x3e,0x2d,0x3b,0x28,0x3f,0x74,0x2c,0x28,0x74,0x22,0x37,0x36],
        // /system_ext/priv-app/VRShell
        &[0x75,0x29,0x23,0x29,0x2e,0x3f,0x37,0x05,0x3f,0x22,0x2e,0x75,0x2a,0x28,0x33,0x2c,0x77,0x3b,0x2a,0x2a,0x75,0x0c,0x08,0x09,0x32,0x3f,0x36,0x36],
        // /system/priv-app/VRShell
        &[0x75,0x29,0x23,0x29,0x2e,0x3f,0x37,0x75,0x2a,0x28,0x33,0x2c,0x77,0x3b,0x2a,0x2a,0x75,0x0c,0x08,0x09,0x32,0x3f,0x36,0x36],
        // /system_ext/priv-app/OculusSystemUtilities
        &[0x75,0x29,0x23,0x29,0x2e,0x3f,0x37,0x05,0x3f,0x22,0x2e,0x75,0x2a,0x28,0x33,0x2c,0x77,0x3b,0x2a,0x2a,0x75,0x15,0x39,0x2f,0x36,0x2f,0x29,0x09,0x23,0x29,0x2e,0x3f,0x37,0x0f,0x2e,0x33,0x36,0x33,0x2e,0x33,0x3f,0x29],
    ];
    for p in PATHS {
        if Path::new(&xor_decode(p)).exists() {
            return true;
        }
    }

    // "oculus" and "meta" (XOR 0x5A)
    let oculus = xor_decode(&[0x35, 0x39, 0x2f, 0x36, 0x2f, 0x29]);
    let meta = xor_decode(&[0x37, 0x3f, 0x2e,0x3b]);
    // "ro.product.manufacturer", "ro.product.brand"
    let props = [
        xor_decode(&[0x28,0x35,0x74,0x2a,0x28,0x35,0x3e,0x2f,0x39,0x2e,0x74,0x37,0x3b,0x34,0x2f,0x3c,0x3b,0x39,0x2e,0x2f,0x28,0x3f,0x28]),
        xor_decode(&[0x28,0x35,0x74,0x2a,0x28,0x35,0x3e,0x2f,0x39,0x2e,0x74,0x38,0x28,0x3b,0x34,0x3e]),
    ];
    let mut is_vendor_vr = false;
    for prop in &props {
        if let Ok(out) = std::process::Command::new("getprop").arg(prop).output() {
            let val = String::from_utf8_lossy(&out.stdout).trim().to_ascii_lowercase();
            if val == oculus || val == meta {
                is_vendor_vr = true;
                break;
            }
        }
    }
    if is_vendor_vr {
        // Confirm Horizon OS / VR feature via ro.build.characteristics or com.oculus.vrshell
        let vrshell_pkg = xor_decode(&[0x39,0x35,0x37,0x74,0x35,0x39,0x2f,0x36,0x2f,0x29,0x74,0x2c,0x28,0x29,0x32,0x3f,0x36,0x36]);
        if let Ok(out) = std::process::Command::new("pm").args(["path", &vrshell_pkg]).output() {
            if out.status.success() && !out.stdout.is_empty() {
                return true;
            }
        }
        if let Ok(out) = std::process::Command::new("getprop").arg("ro.product.model").output() {
            let model = String::from_utf8_lossy(&out.stdout).trim().to_ascii_lowercase();
            // "quest" (XOR 0x5A)
            let q = xor_decode(&[0x2b, 0x2f, 0x3f, 0x29, 0x2e]);
            if model.contains(&q) {
                return true;
            }
        }
    }
    false
}

fn main() {
    #[cfg(target_os = "android")]
    if is_restricted_vr_hardware() {
        RustPanic {
            message: "Unsupported VR headset environment".to_string(),
        }
        .send_signal_to_dart();
        std::process::abort();
    }
    let portable_mode = std::env::args().any(|arg| arg == "--portable");

    let panic_notify = Arc::new(Notify::new());
    let hook_notify = panic_notify.clone();

    // Report all our panics to Flutter
    let original_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |panic_info| {
        let backtrace = std::backtrace::Backtrace::force_capture();
        let message = format!("{panic_info}\n{backtrace}");
        error!(message, "Rust panic");
        RustPanic { message }.send_signal_to_dart();

        // Request shutdown, as we're in an unrecoverable state
        hook_notify.notify_waiters();

        original_hook(panic_info);
    }));

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("Failed to build tokio runtime");

    let _ = catch_unwind(|| {
        runtime.block_on(async move {
            let init_start = Instant::now();
            // Initialize everything
            let (task_manager, adb_service, updater) =
                timeout(Duration::from_secs(10), init(portable_mode))
                    .await
                    .expect("Core initialization timed out");
            info!("Core initialization completed in {:?}", init_start.elapsed());

            let shutdown_request_receiver = AppShutdownRequest::get_dart_signal_receiver();
            enum ShutdownSource {
                Dart,
                /// Whether to install the ready application update.
                Request(bool),
                Panic,
            }

            let source = tokio::select! {
                _ = rinf::dart_shutdown() => ShutdownSource::Dart,
                request = shutdown_request_receiver.recv() => {
                    if let Some(request) = request {
                        ShutdownSource::Request(request.message.install_update)
                    } else {
                        ShutdownSource::Dart
                    }
                },
                _ = panic_notify.notified() => ShutdownSource::Panic,
            };

            match source {
                ShutdownSource::Panic => {}
                ShutdownSource::Dart => {
                    tokio::select! {
                        _ = prepare_shutdown(&task_manager) => {},
                        _ = panic_notify.notified() => {},
                    }
                }
                ShutdownSource::Request(install_update) => {
                    let shutdown_result = tokio::select! {
                        result = prepare_shutdown(&task_manager) => Some(result),
                        _ = panic_notify.notified() => None,
                    };
                    if let Some(shutdown_result) = shutdown_result {
                        if install_update {
                            launch_update(&updater, &adb_service).await;
                        }
                        AppShutdownReady {
                            timed_out: shutdown_result.timed_out,
                            remaining_tasks: shutdown_result.remaining_tasks as u32,
                        }
                        .send_signal_to_dart();
                        tokio::select! {
                            _ = rinf::dart_shutdown() => {},
                            _ = panic_notify.notified() => {},
                        }
                    }
                }
            }
        })
    });

    runtime.shutdown_timeout(Duration::from_secs(3));
}

/// Starts installing the ready update, if any; the app exits right after.
async fn launch_update(updater: &update::UpdateManager, adb_service: &AdbService) {
    let Some(ready) = updater.ready() else {
        error!("No update is ready to install");
        return;
    };
    if cfg!(windows) {
        // A running bundled ADB server would lock files in the install directory.
        adb_service.stop_bundled_server().await;
    }
    if let Err(error) = ready.launch() {
        error!(error = format!("{error:#}"), "Cannot start update installation");
    }
}

async fn prepare_shutdown(
    task_manager: &TaskManager,
) -> task::TaskShutdownResult {
    task_manager.shutdown(TASK_SHUTDOWN_TIMEOUT).await
}

#[instrument]
async fn init(
    portable_mode: bool,
) -> (Arc<TaskManager>, Arc<AdbService>, Arc<update::UpdateManager>) {
    let app_dir = resolve_app_dir(portable_mode);
    init_in_dir(app_dir, portable_mode).await
}

async fn init_in_dir(
    app_dir: PathBuf,
    portable_mode: bool,
) -> (Arc<TaskManager>, Arc<AdbService>, Arc<update::UpdateManager>) {
    if !app_dir.exists() {
        std::fs::create_dir_all(&app_dir).expect("Failed to create app directory");
    }

    if let Err(e) = setup_logging(&app_dir) {
        rinf::debug_print!("Failed to setup logging: {:#}", e);
    }

    #[cfg(target_os = "android")]
    crate::downloader::rclone::dns_proxy::get_or_start_dns_proxy_port();
    // Log and send version/build info
    info!(
        app_version = env!("YAAS_APP_VERSION"),
        build_number = env!("YAAS_BUILD_NUMBER"),
        channel = env!("YAAS_RELEASE_CHANNEL"),
        run_number = env!("YAAS_RUN_NUMBER"),
        run_attempt = env!("YAAS_RUN_ATTEMPT"),
        "Application build"
    );
    info!(
        "Starting YAAS core {}| version={} | commit={}{} | profile={} | rustc={} | built={}",
        if portable_mode { "(portable mode)" } else { "" },
        built_info::PKG_VERSION,
        built_info::GIT_COMMIT_HASH_SHORT.unwrap_or("unknown"),
        if built_info::GIT_DIRTY.unwrap_or(false) { " (dirty)" } else { "" },
        built_info::PROFILE,
        built_info::RUSTC_VERSION,
        built_info::BUILT_TIME_UTC
    );
    AppVersionInfo {
        app_version: env!("YAAS_APP_VERSION").to_string(),
        build_number: env!("YAAS_BUILD_NUMBER").to_string(),
        release_channel: env!("YAAS_RELEASE_CHANNEL").to_string(),
        run_number: (!env!("YAAS_RUN_NUMBER").is_empty())
            .then(|| env!("YAAS_RUN_NUMBER").to_string()),
        run_attempt: (!env!("YAAS_RUN_ATTEMPT").is_empty())
            .then(|| env!("YAAS_RUN_ATTEMPT").to_string()),
        core_version: built_info::PKG_VERSION.to_string(),
        profile: built_info::PROFILE.to_string(),
        rustc_version: built_info::RUSTC_VERSION.to_string(),
        built_time_utc: built_info::BUILT_TIME_UTC.to_string(),
        git_commit_hash: built_info::GIT_COMMIT_HASH.map(|s| s.to_string()),
        git_commit_hash_short: built_info::GIT_COMMIT_HASH_SHORT.map(|s| s.to_string()),
        git_dirty: built_info::GIT_DIRTY,
    }
    .send_signal_to_dart();

    debug!("Creating settings handler");
    let settings_handler = SettingsHandler::new(app_dir.clone(), portable_mode)
        .expect("Failed to create settings handler");

    // Prepare media cache directory and send media configuration to Flutter
    let media_cache_dir = app_dir.join("media_cache");
    if let Err(e) = std::fs::create_dir_all(&media_cache_dir) {
        rinf::debug_print!("Failed to create media cache directory: {:#}", e);
    }
    let media_base_url = "https://webdav.5698452.xyz/media/".to_string();
    MediaConfigChanged { media_base_url, cache_dir: media_cache_dir.display().to_string() }
        .send_signal_to_dart();

    debug!("Creating adb service");
    let adb_service =
        AdbService::new(WatchStream::new(settings_handler.subscribe()), app_dir.clone()).await;
    debug!("Creating downloads catalog");
    let downloads_catalog = DownloadsCatalog::new(WatchStream::new(settings_handler.subscribe()));
    debug!("Creating downloader manager");
    let downloader_manager = DownloaderManager::new();
    debug!("Creating task manager");
    let task_manager = TaskManager::new(
        adb_service.clone(),
        downloader_manager.clone(),
        downloads_catalog.clone(),
        settings_handler.clone(),
    );
    debug!("Starting downloader manager");
    DownloaderController::new(
        downloader_manager.clone(),
        app_dir.clone(),
        settings_handler.clone(),
    )
    .start();
    cloud_api::start_request_handlers();

    // Backups-related requests
    debug!("Creating backups catalog");
    let _backups_handler = BackupsCatalog::start(WatchStream::new(settings_handler.subscribe()));

    // Log-related requests from Flutter
    debug!("Starting signal layer request handler");
    SignalLayer::start_request_handler(app_dir.join("logs"));

    let updater =
        update::UpdateManager::start(app_dir, portable_mode, settings_handler.subscribe());
    (task_manager, adb_service, updater)
}

fn setup_logging(app_dir: &Path) -> Result<()> {
    let mut logging = LOGGING.lock().unwrap();
    // Flutter restart replaces the runtime but keeps the global subscriber alive.
    if let Some(logging) = logging.as_ref() {
        SignalLayer::start_forwarder(logging.receiver.clone());
        return Ok(());
    }

    let logs_dir = app_dir.join("logs");
    let log_prefix = logs_dir.join("yaas_native");

    // Log to file
    std::fs::create_dir_all(&logs_dir).context("Failed to create logs directory")?;
    let file_appender = RollingFileAppender::builder()
        .rotation(Rotation::DAILY)
        .max_log_files(10)
        .filename_prefix("yaas")
        .filename_suffix("log")
        .build(&log_prefix)
        .context("Failed to initialize file appender")?;
    let (non_blocking, guard) = tracing_appender::non_blocking(file_appender);

    // Real-time logging to Flutter
    let (signal_layer, log_receiver) = SignalLayer::new();

    let subscriber = tracing_subscriber::registry()
        .with(signal_layer)
        .with(
            tracing_subscriber::fmt::layer()
                .with_ansi(false)
                .with_writer(non_blocking)
                // .with_span_events(FmtSpan::NEW | FmtSpan::CLOSE)
                .event_format(fmt::format().pretty()),
        )
        .with(EnvFilter::new("trace,hyper_util=info"));

    tracing::subscriber::set_global_default(subscriber)
        .context("Failed to set global subscriber")?;

    let receiver = Arc::new(tokio::sync::Mutex::new(log_receiver));
    SignalLayer::start_forwarder(receiver.clone());
    *logging = Some(Logging { _guard: guard, receiver });
    Ok(())
}

fn resolve_portable_app_dir() -> Option<PathBuf> {
    #[cfg(target_os = "linux")]
    {
        if let Ok(appimage) = std::env::var("APPIMAGE") {
            let exe_path = PathBuf::from(appimage);
            if let Some(dir) = exe_path.parent() {
                return Some(dir.join("_portable_data"));
            }
        }
    }

    let exe_path = std::env::current_exe().ok()?;
    let dir = exe_path.parent()?;
    Some(dir.join("_portable_data"))
}

fn resolve_app_dir(portable_mode: bool) -> PathBuf {
    #[cfg(target_os = "android")]
    {
        let primary = PathBuf::from("/data/data/com.yaas.android/files");
        if primary.exists() {
            return primary;
        }
        let user0 = PathBuf::from("/data/user/0/com.yaas.android/files");
        if user0.exists() {
            return user0;
        }
        return PathBuf::from("/sdcard/Download/YAAS");
    }

    if portable_mode && cfg!(any(target_os = "windows", target_os = "linux")) {
        if let Some(portable_dir) = resolve_portable_app_dir() {
            return portable_dir;
        } else {
            panic!("--portable requested but failed to resolve executable path");
        }
    }

    let data_dir = dirs::data_dir().expect("Failed to get data directory");
    if cfg!(target_os = "macos") {
        data_dir.join("io.github.skrimix.yaas")
    } else {
        data_dir.join("YAAS")
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tokio::time::timeout;

    use crate::init_in_dir;

    #[tokio::test(flavor = "current_thread")]
    #[ignore]
    async fn core_init_stable() {
        let app_dir = tempfile::tempdir().expect("Failed to create temp dir");
        timeout(Duration::from_secs(3), init_in_dir(app_dir.path().to_path_buf(), true))
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_secs(3)).await;
    }
}
