# ACPI и известные проблемы Hasee TX9 / Clevo N960Kx

Дата анализа: 2026-12-02
Модель: Notebook N960Kx (Hasee TX9)
BIOS: INSYDE 1.07.14 (2022-05-18)
ОС: Ubuntu 24.04.5, ядро 7.0.0-44-generic

Дамп таблиц: `acpidump` → DSDT + 20 SSDT (INSYDE, CPU PM, `TbtTypeC`,
`UsbCTable`, `NvdTable`, `IgfxSsdt` и т.д.), разбор через `iasl`.

## 1. Крышка: `_Q0D`/`_Q15` не уведомляют `LID0`

В DSDT:

```asl
Device (LID0) {
    Name (LIDF, Zero)          // объявлен, но нигде не присваивается
    Method (_LID) { ... Return (EC.LSTE) ... }
}

Method (_Q0D) {
    If (^^^^LID0.LIDF) { WNTY (0xC2, 0xC2) }
    Else { Notify (SLPB, 0x80) }        // sleep button, НЕ LID0
}

Method (_Q15) {
    ...
    If (^^^^LID0.LIDF) { WNTY (0xC2, 0xC2) }
    Else { Notify (SLPB, 0x80) }        // sleep button, НЕ LID0
}

Method (_Q1B) {
    If (^^^^LID0.LIDF) { ... }
    Else {
        LIDS = LSTE
        If (LSTE) { Notify (LID0, 0x80) }   // единственный Notify(LID0)
        Else { WNTY (0xC0, 0xC0) }
    }
}
```

`WNTY` уведомляет только Windows WMI-устройство `DCHU`:

```asl
Method (WNTY, 2) {
    If (^^^^DCHU.HKDR) {
        ^^^^DCHU.EVNT = Arg0
        Notify (DCHU, Arg1)
    }
}
```

Вывод: `LIDF` всегда 0; `_Q0D`/`_Q15` (наиболее вероятные события EC при
закрытии/открытии) не делают `Notify(LID0)`, а `_Q1B` на этой прошивке,
судя по поведению, не приходит. Поэтому logind не видит крышку, и нужен
polling-сервис `lid-suspend.service`.

Это косяк ACPI/EC, а не Linux. Патч DSDT теоретически возможен (добавить
`Notify(LID0)` в `_Q0D`/`_Q15`), но требует подмены ACPI-таблиц и рискован;
polling-сервис безопаснее.

## 2. Термозона `TZ0`: отсутствует `_AL0`

```asl
ThermalZone (TZ0) {
    Method (_AC0) { Return (0x0EF8) }   // 110 °C active trip
    Method (_TMP)  { ... }
    Method (_CRT)  { ... }              // 120 °C critical
    Method (_PSV)  { ... }              // 110 °C passive
    // _AL0 отсутствует
}
```

Ядро при загрузке:

```
ACPI: \_TZ_.TZ0_: _AL0 evaluation failure
```

`_AL0` — список active cooling devices; его нет. `acpitz` регистрирует
только critical trip point (120 °C), без active/passive. Вентиляторами
управляет EC через `tuxedo-drivers`/TCC, а не ACPI. Это косяк прошивки, но
не критичный: температуры в норме, TCC работает. SSDT-overlay с `_AL0`
возможен, но это продвинутый и рискованный путь.

## 3. `_Q62` и USB-C: неверный путь `^^^^UBTC`

В DSDT, в `_Q62`:

```asl
Method (_Q62) {
    If ((UCMS == One)) {
        ^^^^UBTC.MGI0 = MGI0
        ^^^^UBTC.MGI1 = MGI1
        ...
    }
}
```

Из `\_SB.PC00.LPCB.EC` четыре `^` ведут в корень `\`, т.е. `\UBTC`, а
`UBTC` находится в `\_SB.UBTC` (SSDT4 `UsbCTable`). Правильно — `^^^UBTC`.

`iasl` подтверждает:

```
ACPI Error: ^^UBTC.MGI0: Path has too many parent prefixes (^)
ACPI Error: AE_NOT_FOUND, During name lookup/catalog
```

В runtime-логах ошибок `UBTC/MGI` не было — значит `_Q62` пока не
срабатывал. Но при USB-C/Thunderbolt-событиях mux может не переключиться.
На mini-DP/HDMI (NVIDIA) это не влияет.

## 4. Что в порядке

- `_OSI`: до `Windows 2015`; для BIOS 2022 года нормально, Linux матчит 2015.
- `FACP`: RTC wake from S4, reset register; `mem_sleep = s2idle [deep]` — S3.
- `_PTS`/`_WAK`: есть, обрабатывают S3/S4, Thunderbolt, TPM, NVIDIA.
- `_PRW`: `XHCI` S3 enabled, `PEGP` disabled — нормально.
- `DMAR`: RMRR `0x9b000000–0x9f3fffff` для графики — нормально.
- `SSDT`: `TbtTypeC`, `UsbCTable`, `NvdTable`, `IgfxSsdt`, CPU PM — обычный набор.
- `PTDT`: INSYDE/RKL vendor-таблица, без явных проблем.
- `NHLT`: аудио-топология (Realtek ALC256) — нормально.
- Единственная runtime ACPI-ошибка — `_AL0 evaluation failure`; других
  `ACPI Error/Warning` нет.

## 5. Известные проблемы из сети

| Проблема | Применимо | Комментарий |
|---|---|---|
| Sleep/Wake, Trackpad, mini-DP (macOS) | Частично | [linlinger/hasee-N960Kx-hackintosh](https://github.com/linlinger/hasee-N960Kx-hackintosh). Под Linux trackpad/mini-DP работают; sleep/wake — см. sound-fix. |
| Один DP напрямую на dGPU | Да | [aslose117/TX9-N960kx-hackintosh](https://github.com/aslose117/TX9-N960kx-hackintosh). Под macOS не работает; под Linux — NVIDIA. |
| Wi-Fi regulatory `00` | Да | `cfg80211.ieee80211_regdom=00`, в логах `regulatory prevented using AP config, downgraded`. Лечится `sudo iw reg set RU` или `cfg80211.ieee80211_regdom=RU`. |
| PCIe ASPM: случайные зависания | Уже обойдено | В cmdline стоит `pcie_aspm=off` — известный Clevo-воркэраунд. |
| Конфликт `thermald`/`tccd`/`power-profiles-daemon` | Да | Сейчас активны все три; `thermald --adaptive` может держать ~23 Вт и конфликтовать с TCC. Стоит оставить один менеджер. |
| TCC не показывает fan/temp | Да, исправлено | Не связано с `_AL0`: официальный `tccd` читает только `temp2` из `FANINFO`, а на N960Kx CPU-температура лежит в `byte1`. Патч: [`patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch`](../patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch), инструкция: [README §5](../README.md#5-tcc-температуры-cpugpu). Community-замены: [p-fpv/clevo-n960kx-control-center-slop](https://github.com/p-fpv/clevo-n960kx-control-center-slop), [agramian/clevo-fan-control](https://github.com/agramian/clevo-fan-control). |
| Wi-Fi Realtek 8821: 2.4 ГГц / 30 Мбит | Нет | Вариант из [4PDA](https://4pda.to/forum/index.php?showtopic=1069050); у нас Intel AX201. |
| BIOS/EC-моды | Не баг | B107014, 140W VBIOS, разблокировка advanced-меню: [NotebookTalk](https://notebooktalk.net/topic/965-clevo-n960kx-n960kr-thread-bios-unlock-cooling-mods-etc/), [lalaki.cn](https://lalaki.cn/fw/). У нас 1.07.14. |

## 6. Рекомендации

1. Крышка — оставить `lid-suspend.service`, DSDT не патчить.
2. Wi-Fi — выставить regulatory domain (`iw reg set RU` / параметр ядра).
3. Power — оставить что-то одно: `tccd` (вентиляторы/EC) или
   `power-profiles-daemon`; `thermald --adaptive` желательно отключить и
   протестировать температуры/производительность.
4. `_AL0` — не трогать, пока нет проблем с охлаждением.
5. `_Q62`/UBTC — не трогать, если USB-C/Thunderbolt alt-mode не используется.
6. `pcie_aspm=off` — оставить.

## Источники

- https://github.com/linlinger/hasee-N960Kx-hackintosh
- https://github.com/aslose117/TX9-N960kx-hackintosh
- https://notebooktalk.net/topic/965-clevo-n960kx-n960kr-thread-bios-unlock-cooling-mods-etc/
- https://4pda.to/forum/index.php?showtopic=1069050
- https://github.com/HawkOsm/clevo-linux-fixes
- https://github.com/agramian/clevo-fan-control
- https://github.com/p-fpv/clevo-n960kx-control-center-slop
- https://linux-hardware.org/?probe=951a35fd16
- https://lalaki.cn/fw/
