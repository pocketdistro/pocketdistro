# Pocket Distro Pro — wording changes (DRAFT, not applied)

Nothing below is published. The current texts say "no in-app purchases"; with Pro that stops
being true, so every place changes at the same time as the App Store release that adds Pro.

## Principle
Pocket Distro stays free and complete: Linux, every distribution, Programs, Claude Code,
Shortcuts/Siri, background running, themes. Pro is one optional purchase that adds
Pocket Distro Desktop (windows, VS Code, Files, monitor use). No ads, no subscription.

## README.md (line 4, end)
- Now: `Free, no ads, no in-app purchases, open source.`
- New: `Free and open source, no ads. Pocket Distro Desktop (windows, VS Code, an external monitor) is an optional one-time purchase; everything else stays free.`

## Site FAQ (docs/index.html, scripts/landing-page.py)
- Now: `Yes, free with no ads or purchases, and open source under the GPL-3.0.`
- New: `Yes. Pocket Distro is free, with no ads, and open source under the GPL-3.0. One optional purchase, Pocket Distro Desktop, adds a desktop with windows and VS Code; nothing that was free before was taken away.`

## App Store description (store/listing.json)
en-US
- Now: `Pocket Distro is free and open source (GPL-3.0), with no ads and no in-app purchases.`
- New: `Pocket Distro is free and open source (GPL-3.0), with no ads. Pocket Distro Desktop, an optional one-time purchase, adds windows you move and resize, VS Code and work on an external monitor; everything else stays free.`

tr
- Now: `Pocket Distro ücretsiz ve açık kaynaklıdır (GPL-3.0); reklam ve uygulama içi satın alma yoktur.`
- New: `Pocket Distro ücretsiz ve açık kaynaklıdır (GPL-3.0), reklam yoktur. İsteğe bağlı, tek seferlik satın alınan Pocket Distro Masaüstü; taşınıp boyutlandırılan pencereler, VS Code ve harici monitörde çalışma ekler. Geri kalan her şey ücretsiz kalır.`

zh-Hans
- New: `Pocket Distro 免费且开源（GPL-3.0），无广告。可选的一次性购买 Pocket Distro 桌面，提供可移动和调整大小的窗口、VS Code 以及外接显示器支持；其他一切仍然免费。`

zh-Hant
- New: `Pocket Distro 免費且開源（GPL-3.0），無廣告。可選的一次性購買 Pocket Distro 桌面，提供可移動和調整大小的視窗、VS Code 以及外接顯示器支援；其他一切仍然免費。`

## App Review notes (store/review-notes.txt, item 7)
- Now: `No user accounts, no social features, no payments, no ads.`
- New: `No user accounts, no social features, no ads. One non-consumable in-app purchase (com.heyobi.lxterm.pro, Pocket Distro Desktop) through StoreKit; Restore Purchase on the same screen.`

## In-app purchase record (App Store Connect)
- Reference name: Pocket Distro Pro · Product ID: com.heyobi.lxterm.pro · Non-consumable
- Display name: Pocket Distro Desktop · Description: Windows, VS Code and an external monitor.
- Price: $6.99 at launch, then $9.99 (decided by the user on 2026-12-22)
- Needs: Paid Apps Agreement, bank and tax info in App Store Connect (user)
