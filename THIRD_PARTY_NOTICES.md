# Third-party notices

CarrierSA is a fork and redesign of **CarrierSwitch**, released under **GNU General Public License v3.0 or later (GPL-3.0-or-later)**.

## Upstream & Referenced Projects

1. **CarrierSwitch** by campsv  
   - Project: <https://github.com/campsv/CarrierSwitch>  
   - License: GPL-3.0-or-later  
   - Role: Upstream base project providing the XcodeGen setup, CoreTelephony data-slot detection, filesystem safety engine, and SwiftUI architecture.

2. **iphone18promax5ga** by biglod  
   - Project: <https://github.com/biglod/iphone18promax5ga>  
   - License: GPL-3.0-or-later  
   - Role: Architectural reference for in-place Carrier Bundles Overlay patching, mounting official signed `.der.pri` files via `../` relative `DerPriFileName` paths, and `0555 + uchg` (`UF_IMMUT`) directory write-protection.

3. **WQ Files (Worse Query Files)** by kolbicz  
   - Project: <https://github.com/kolbicz/WQFiles>  
   - Version used: 0.9.75, commit `a5fb9c70839e4774e9614929529cb3bad83ba60e` (2026-12-19)  
   - License: GPL-3.0-or-later — full text in [`LICENSE`](LICENSE) and [`Vendor/WQAccess/LICENSE`](Vendor/WQAccess/LICENSE).  
   - Copied files (unmodified): `WQAccess.h/m`, `WQAccessSafety.h`, `WQCore.h/m`, `WQHotdog.h/m`, `WQLocalization.h/m`, `WQScanJournal.h`, `WQLaunchServices.h/m`.

4. **hotd0g** by Simon Münch (lostfnm)  
   - Project: <https://github.com/lostfnm/hotd0g>  
   - License: GPL-3.0-or-later  
   - Role: Siri Shortcuts XPC / PhotosFileProvider / LocalStorage bookmark technique used by `WQHotdog.m`.

5. **worse_query** by Taj C (forcequit)  
   - Project: <https://github.com/forcequitOS/worse_query>  
   - License: GPL-3.0-or-later  
   - Role: App Group token technique and cache layout used by `WQAccess.m`.

Apple, iPhone, iOS, CMHK, CMCC, and Singtel names are trademarks of their respective owners. This project is not affiliated with or endorsed by any of them.
