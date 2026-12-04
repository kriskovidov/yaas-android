# YAAS (Android)

Android smartphone & tablet client for sideloading applications and managing Meta Quest headsets without a PC. Built with a Material Design 3 UI (Flutter) and a Rust core.

> **Note:** This application is designed exclusively for Android smartphones and tablets. Running it directly on Meta Quest headsets is intentionally blocked.

## Features

- **Wi-Fi & Hotspot ADB:** Automatic mDNS discovery, local/hotspot subnet scanning (`:5555`), manual `IP:port` connection, and Android Wireless Debugging pairing.
- **USB OTG ADB:** Direct Type-C ↔ Type-C cable connection via Android `UsbManager` without root.
- **Responsive Mobile UI:** Adaptive layout for phones (portrait & landscape with bottom `NavigationBar`) and tablets (`NavigationRail`).
- **Companion Bridge:** Built-in local server (`47832`/`47833`) with 6-digit PIN pairing for remote control from **YAAS Companion** in VR.
- **Full YAAS Core:** App management, backups, local APK/OBB sideloading, downloader sources (rclone + 7zz), and task queue.

## Connecting to Meta Quest

1. Enable **Developer Mode** and **Wireless Debugging** (or USB Debugging) on your Meta Quest.
2. Connect your phone and Quest to the same Wi-Fi network (or connect the Quest to your phone's **Wi-Fi Hotspot**), or connect them via a **USB-C OTG cable**.
3. Open YAAS on your Android phone, select the discovered Quest (or pair using the 6-digit code / connect via USB), and approve the ADB debugging prompt inside the headset.

## Data Storage

- Downloads: `/sdcard/Download/YAAS`
- Backups: `/sdcard/YAAS_backups`

## License

This project is licensed under the MIT License. See `LICENSE` for details.

Based on [YAAS](https://github.com/skrimix/yaas) by skrimix.
