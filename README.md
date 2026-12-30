# Hasee TX9 / Clevo N960Kx — Ubuntu fixes

Фиксы и небольшие улучшения для Ubuntu 24.04 (проверено на Hasee TX9 /
Clevo N960Kx, ядро 7.0.0-44):

0. [PCIe ASPM и TUXEDO VRAM](#0-pcie-aspm-и-tuxedo-vram) — базовая настройка перед остальными фиксами.
1. [Звук после сна](#1-звук-после-сна) — зависание resume, звук и Wi-Fi после пробуждения.
2. [Долгий вход после пароля](#2-долгий-вход-после-пароля) — 20–30 секунд до рабочего стола.
3. [Закрытие крышки не уходит в сон](#3-закрытие-крышки-не-уходит-в-сон) — ACPI lid workaround.
4. [Docker не стартует при загрузке](#4-docker-не-стартует-при-загрузке) — опциональное ускорение загрузки.
5. [TCC: температуры CPU/GPU](#5-tcc-температуры-cpugpu) — патч `tccd` для Clevo N960Kx.
6. [Известные ACPI/прошивочные особенности](#6-известные-acpiпрошивочные-особенности).

На этой машине уже применены все фиксы, включая `pcie_aspm=off`,
TUXEDO-пакет VRAM и патч `tccd` для температур CPU/GPU; автозапуск Docker
отключён.
Сводка и текущее состояние: [docs/applied-fixes.md](docs/applied-fixes.md).
Разбор ACPI и известных проблем: [docs/acpi-notes.md](docs/acpi-notes.md).

---

## 0. PCIe ASPM и TUXEDO VRAM

Две базовые настройки, которые были на этой машине и теперь воспроизводятся
скриптом:

- **`pcie_aspm=off`** — известный Clevo-воркэраунд от случайных зависаний
  (проблемы PCIe ASPM). На этой машине параметр уже был в `/etc/default/grub`;
  скрипт добавляет его через `/etc/default/grub.d/10-pcie-aspm-off.cfg`, если
  его ещё нет.
- **`tuxedo-fix-nvidia-preserve-vram-suspend`** — пакет TUXEDO, добавляет:
  ```
  nvidia.NVreg_PreserveVideoMemoryAllocations=1
  nvidia.NVreg_TemporaryFilePath=/var/tmp
  ```
  чтобы не было артефактов/глюков графики после suspend/resume. Если
  репозиторий TUXEDO не настроен, скрипт скачивает официальный
  `tuxedo-repository` и настраивает его.

```bash
sudo ./install-prereqs.sh              # применить оба
sudo ./install-prereqs.sh --dry-run    # показать, что будет сделано
sudo ./install-prereqs.sh --no-pcie    # только TUXEDO-пакет
sudo ./install-prereqs.sh --no-tuxedo  # только pcie_aspm=off
sudo ./install-prereqs.sh --uninstall  # убрать pcie_aspm drop-in
```

Перезагрузка нужна, чтобы параметры ядра применились.

---

## 1. Звук после сна

### Проблема

После выхода из сна на Hasee TX9 (Clevo N960Kx) может пропадать звук.
Распространённый воркэраунд — удалить и заново просканировать Intel HDA
контроллер:

```sh
echo 1 > /sys/bus/pci/devices/0000:00:1f.3/remove
echo 1 > /sys/bus/pci/rescan
```

Если делать это прямо в `systemd-sleep` hook, иногда `snd_hda_intel`
зависает в `snd_card_free()` на несколько минут. Тогда:

- `systemd-suspend` не завершается;
- NetworkManager не получает `PrepareForSleep(false)` и остаётся в `ASLEEP`
  (Wi-Fi не поднимается);
- следующий уход в сон падает с
  `There's already a shutdown or sleep operation in progress`.

### Решение

Hook `99_restart_sound` не выполняет сброс HDA синхронно, а запускает его
**отдельным transient-юнитом**:

```sh
systemd-run --no-block --collect /bin/sh -c '...remove...rescan...'
```

Поэтому даже если `snd_hda_intel` снова зависнет, resume завершится,
NetworkManager проснётся, а звук восстановится отдельно.

`zz-nm-resume` — страховка: если NetworkManager всё же остался в `asleep`,
он перезапускается через 10 секунд после resume. В `.deb` 1.1 она ставится
по умолчанию; при установке скриптом добавьте `--with-nm`.

Адрес Intel HDA определяется автоматически (на TX9 это `0000:00:1f.3`).

### Установка

```bash
# .deb (рекомендуется; ставит и sound hook, и zz-nm-resume)
sudo apt install ./sound-fix_1.1_all.deb

# или скриптом (только sound hook)
sudo ./install-sound-fix.sh
```

Перезагрузка не нужна — hook читается при следующем сне.

```bash
sudo ./install-sound-fix.sh --with-nm    # + страховка NetworkManager
sudo ./install-sound-fix.sh --dry-run    # показать, что будет сделано
sudo ./install-sound-fix.sh --uninstall  # удалить хуки
```

### Проверка

```bash
systemctl suspend
# после пробуждения:
journalctl -b -1 | grep -E 'audio-resume|nm-resume'
journalctl -b -1 -u NetworkManager | grep 'sleep:'
```

Ожидаемо:

```
audio-resume: scheduling Intel HDA reset (detached)
audio-resume: Intel HDA controller restored
```

И у NetworkManager должны быть обе строки:

```
manager: sleep: sleep requested
manager: sleep: wake requested
```

### Откат

```bash
sudo apt remove hasee-tx9-sound-fix
# или
sudo ./install-sound-fix.sh --uninstall
```

Перед установкой существующие хуки сохраняются в
`/root/sound-fix-backups/<дата-время>/`.

### Важно

- Hook кладётся в `/usr/lib/systemd/system-sleep/` — стандартное место для
  systemd-sleep-скриптов. Он **не привязан к версии ядра** и переживает
  обновления.
- Адрес HDA определяется по `class=0x040300`, `vendor=0x8086`. Если Intel HDA
  нет, установка прервётся без изменений.
- Сброс HDA — воркэраунд. Если после обновления ядра звук после сна работает
  без него, hook можно удалить.

---

## 2. Долгий вход после пароля

### Проблема

После ввода пароля до появления рабочего стола (Cinnamon) проходило
**20–30 секунд**. `xrandr --query` при этом выполнялся **2.8–4.7 секунды**,
хотя `xrandr --query --current` — мгновенно.

Причины (обе — опрос дисплеев в Xorg):

1. **EDID встроенной панели** перечитывался по DDC при каждом полном
   `xrandr`-запросе (~1.4 с на чтение). Загрузка/логин делают несколько
   таких запросов.
2. **Неиспользуемые USB-C/Thunderbolt DP-выходы Intel** давали по
   **32 AUX-таймаута** (~0.67 с каждый) при каждом опросе.

NVIDIA и физические HDMI/mini-DP здесь ни при чём: все 10 выходов NVIDIA
опрашиваются за ~5 мс.

Важно: **имена DRM-коннекторов зависят от порядка загрузки драйверов**.
На ядре 7.0.0-44 Intel-выходы назывались `eDP-1`, `DP-1`, `DP-2`, а после
обновления до 7.0.0-56 `nvidia-drm` стал регистрироваться раньше `i915`,
и они стали `eDP-2`, `DP-5`, `DP-6`. Из-за этого старые параметры
`drm.edid_firmware=eDP-1:...` и `video=DP-1:d video=DP-2:d` перестали
работать (второй даже отключал выходы NVIDIA), и долгий вход вернулся.
Начиная с `login-fix 1.1` скрипт сам определяет имена из
`/sys/class/drm` при установке.

### Решение

1. EDID панели кэшируется в `/lib/firmware/edid/panel.bin`, в cmdline
   добавляется:

   ```
   drm.edid_firmware=<текущий eDP>:edid/panel.bin
   ```

   Сейчас это `eDP-2`; на старом ядре было `eDP-1`.

2. Неиспользуемые (первые два) DP-выхода Intel отключаются:

   ```
   video=<DP-A>:d video=<DP-B>:d
   ```

   Сейчас это `video=DP-5:d video=DP-6:d`; на старом ядре было
   `video=DP-1:d video=DP-2:d`.

Оба параметра лежат в `/etc/default/grub.d/`, плюс ставится hook для
initramfs. Имена коннекторов определяются при установке, поэтому после
обновления ядра, которое меняет их нумерацию, нужно один раз перезапустить
`sudo login-fix` (или переустановить `.deb`) и перезагрузиться.

### Установка

```bash
# .deb (рекомендуется)
sudo apt install ./login-fix_1.1_all.deb
sudo reboot

# или скриптом
sudo ./install-login-fix.sh
sudo reboot
```

Варианты:

```bash
sudo login-fix --no-video      # только EDID, если нужен USB-C-видео на Intel
sudo login-fix --with-docker   # ещё и не стартовать docker при загрузке
sudo login-fix --dry-run       # показать, что будет сделано
sudo login-fix --uninstall     # откатить
```

### Проверка

```bash
cat /proc/cmdline | grep -o 'drm.edid_firmware=[^ ]*'
cat /proc/cmdline | grep -o 'video=[^ ]*'
time xrandr --query
```

Ожидаемо: параметры на месте, `xrandr --query` — доли секунды (было ~2.9 с),
вход после пароля — несколько секунд (было 20–30 с).

На этом ноутбуке после фикса:

| Метрика | Было | Стало |
|---|---:|---:|
| `xrandr --query` | 2.9 с | **0.25 с** |
| `xrandr --listproviders` | 4.7 с | **0.31 с** |
| Вход: пароль → Cinnamon | 29–31 с | **~6.5 с** |
| userspace при загрузке | 27–28 с | **12.8 с** |

### Откат

```bash
sudo apt remove login-fix
# или
sudo ./install-login-fix.sh --uninstall
```

`postrm` удалит созданные конфиги/hook/EDID и снова выполнит
`update-grub` + `update-initramfs`.

### Важно

- Если используется **видео через USB-C/Thunderbolt** на встроенной графике
  Intel, ставьте с `--no-video`: иначе первые два DP-выхода Intel (сейчас
  `DP-5`/`DP-6`, на старом ядре `DP-1`/`DP-2`) будут отключены.
  HDMI и оба mini-DP (на NVIDIA) не затрагиваются.
- Если после обновления ядра снова стал долгим вход, сравните
  `/proc/cmdline` с текущими именами в `/sys/class/drm/card*-*` и
  перезапустите `sudo login-fix` — скрипт подставит актуальные коннекторы.
- EDID считывается с текущей панели при установке. Если панель/ноутбук другой,
  скрипт попробует найти подключённый `eDP-*`; при отсутствии EDID EDID-часть
  пропускается с предупреждением.
- Параметры в `grub.d` применяются ко всем ядрам в меню GRUB.
- При установке ядра не через apt (ручная сборка) выполните
  `sudo update-initramfs -u -k all && sudo update-grub`.

---

## 3. Закрытие крышки не уходит в сон

### Проблема

На чистой Ubuntu закрытие крышки ноутбука не уводит систему в сон:
ACPI-событие не доходит до logind (или `HandleLidSwitch` не срабатывает),
поэтому ноутбук остаётся включённым.

### Решение

Небольшой сервис `lid-suspend.service` раз в секунду читает состояние
ACPI-крышки и при `closed` вызывает `systemctl suspend`.

Скрипт сам находит путь (`/proc/acpi/button/lid/*/state`, на TX9 —
`/proc/acpi/button/lid/LID0/state`), пишет события в journal с тегом
`lid-suspend` и перезапускается systemd при сбое.

Если на системе уже есть ручной `monitor-lid.service`, установщик/пакет
отключает его, чтобы не было двух запросов на suspend одновременно.

### Установка

```bash
# .deb (рекомендуется)
sudo apt install ./lid-suspend_1.0_all.deb

# или скриптом
sudo ./install-lid-suspend.sh
```

Перезагрузка не нужна — сервис запускается сразу.

```bash
sudo ./install-lid-suspend.sh --dry-run    # показать, что будет сделано
sudo ./install-lid-suspend.sh --uninstall  # остановить и удалить
```

### Проверка

```bash
systemctl status lid-suspend.service
journalctl -u lid-suspend.service -b
```

Закрыть крышку, дождаться сна, открыть. После пробуждения:

```bash
journalctl -b -1 | grep lid-suspend
```

Ожидаемо:

```
lid-suspend: using /proc/acpi/button/lid/LID0/state
lid-suspend: lid state: closed
lid-suspend: lid closed, suspending
```

### Откат

```bash
sudo apt remove hasee-tx9-lid-suspend
# или
sudo ./install-lid-suspend.sh --uninstall
```

### Важно

- Это воркэраунд. Если в вашей системе `logind` сам корректно обрабатывает
  крышку (`HandleLidSwitch=suspend`), отдельный сервис не нужен.
- Если хочется, чтобы крышку обрабатывал только скрипт, а logind не мешал,
  можно добавить в `/etc/systemd/logind.conf.d/10-lid.conf`:

  ```ini
  [Login]
  HandleLidSwitch=ignore
  HandleLidSwitchExternalPower=ignore
  HandleLidSwitchDocked=ignore
  ```

  и перезагрузиться. По умолчанию установщик logind не трогает.
- Старые ручные файлы (`/etc/systemd/system/monitor-lid.service`,
  `/etc/suspend.sh`) сохраняются в `/root/lid-suspend-backups/<дата-время>/`.

---

## 4. Docker не стартует при загрузке

Docker не нужен при загрузке: отключены `docker.service` и
`containerd.service`, а `docker.socket` оставлен включённым для запуска по
требованию.

```bash
sudo ./docker-off.sh            # применить
sudo ./docker-off.sh --status   # статус
sudo ./docker-off.sh --enable   # вернуть автозапуск
```

Контейнеры, запущенные сейчас, работают до перезагрузки. После неё Docker
не стартует, пока его не запустить вручную (`sudo systemctl start docker`
или `docker ps` через сокет).

---

## 5. TCC: температуры CPU/GPU

### Проблема

После обновления **TUXEDO Control Center** до 3.1.4 на N960Kx дашборд
показывал `0 °C` для CPU и не показывал температуру dGPU, а вентиляторы
уходили в 100%.

Причина не в `coretemp`, NVIDIA или обновлении драйверов. Официальный
`tccd` читает температуры вентиляторов из `tuxedo_io` и **всегда берёт
байт `temp2`** из ответа `FANINFO`:

```text
Fan1 (CPU): 0x000130ff -> speed=100%, byte1=48 °C, byte2=1 °C
Fan2 (GPU): 0x002f01ff -> speed=100%, byte1=1 °C,  byte2=47 °C
Fan3:       0x00000100 -> speed=0%,   byte1=1 °C,  byte2=0 °C
```

У CPU температура лежит в `byte1`, поэтому `tccd` получает `1 °C`,
`getNumberTempsAvailable()` возвращает `0`, и TCC выставляет всем датчикам
`0 °C`. Кулер при этом считает, что температура нулевая, и включает
максимум.

Патч в этом репозитории:

```text
patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch
```

Он добавляет в `FanControlTuxedoIO.getFanTemperature()` чтение температуры
CPU из `coretemp` (`/sys/class/hwmon/*/name == coretemp`,
`temp1_input`). GPU остаётся на штатном `FANINFO2`/`temp2`.

### Автоматически

Скрипт сам определяет установленную версию TCC, клонирует нужный тег,
применяет патч, собирает `tccd`, делает бэкап и устанавливает его:

```bash
cd ~/assistent/hasee-tx9-ubuntu-fix
./install-tcc-tempfix.sh
```

Полезные варианты:

```bash
./install-tcc-tempfix.sh --dry-run        # показать план без изменений
./install-tcc-tempfix.sh --version 3.1.4  # собрать конкретный тег
./install-tcc-tempfix.sh --build-only     # только собрать, не ставить
./install-tcc-tempfix.sh --keep-build     # оставить дерево исходников
./install-tcc-tempfix.sh --rollback       # вернуть последний tccd.bak-*
```

По умолчанию исходники и готовый бинарник лежат в
`~/.cache/tcc-tempfix/`. Для установки скрипт использует `sudo`; сам он
запускается от обычного пользователя.

### Вручную

Нужен Node.js 24 и инструменты сборки:

```bash
sudo apt install build-essential
# если Node.js ещё нет или версия < 24:
curl -fsSL https://deb.nodesource.com/setup_24.x | sudo -E bash -
sudo apt install -y nodejs
node --version   # v24.x
```

Собрать `tccd` из исходников TCC 3.1.4 с патчем:

```bash
cd ~/assistent/hasee-tx9-ubuntu-fix

TCC_VERSION=3.1.4
BUILD=/tmp/tcc-$TCC_VERSION

git clone --depth=1 --branch v$TCC_VERSION \
  https://github.com/tuxedocomputers/tuxedo-control-center.git "$BUILD"
cd "$BUILD"

git apply \
  ~/assistent/hasee-tx9-ubuntu-fix/patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch

# --ignore-scripts: не запускать electron-builder, он для tccd не нужен
npm ci --ignore-scripts

# нативный модуль TuxedoIOAPI
npx node-gyp rebuild --release

# tsc + esbuild + pkg -> dist/.../data/service/tccd
npm run build-service-prod
```

Проверить сборку:

```bash
"$BUILD/dist/tuxedo-control-center/data/service/tccd" --version
# TUXEDO Control Center v3.1.4 ...
```

Установить с бэкапом текущего бинарника:

```bash
D=/opt/tuxedo-control-center/resources/dist/tuxedo-control-center/data/service
sudo cp -a "$D/tccd" "$D/tccd.bak.$(date +%F)"
sudo install -m 755 \
  "$BUILD/dist/tuxedo-control-center/data/service/tccd" \
  "$D/tccd"
sudo systemctl restart tccd
```

Проверка:

```bash
systemctl status tccd
journalctl -u tccd -b --no-pager | tail -30

# включить сбор сенсоров, как это делает открытый дашборд
busctl --system call com.tuxedocomputers.tccd \
  /com/tuxedocomputers/tccd \
  com.tuxedocomputers.tccd SetSensorDataCollectionStatus b true

gdbus call --system --dest com.tuxedocomputers.tccd \
  --object-path /com/tuxedocomputers/tccd \
  --method com.tuxedocomputers.tccd.GetFanDataJSON
```

В JSON `cpu.temp.data` и `gpu1.temp.data` должны быть нормальными
температурами (например, 60–80 и 40–55), а не `0`/`1`. В дашборде CPU
температура должна совпадать с `sensors`/`coretemp`, dGPU — с
`nvidia-smi`.

### После обновления TCC

`apt upgrade tuxedo-control-center` заменяет
`/opt/tuxedo-control-center/.../data/service/tccd` официальным бинарником,
поэтому патч слетает. После каждого обновления проще всего запустить:

```bash
./install-tcc-tempfix.sh
```

Скрипт сам определит новую версию, соберёт её и установит. Если он не смог
применить патч, ниже — ручной порядок действий.

1. Посмотреть новую версию TCC:
   ```bash
   /opt/tuxedo-control-center/resources/dist/tuxedo-control-center/data/service/tccd --version
   ```
2. Повторить сборку из тега этой версии (`v3.2.0`, `v3.2.1` и т.д.):
   ```bash
   TCC_VERSION=3.2.0   # заменить на актуальную версию
   BUILD=/tmp/tcc-$TCC_VERSION
   git clone --depth=1 --branch v$TCC_VERSION \
     https://github.com/tuxedocomputers/tuxedo-control-center.git "$BUILD"
   cd "$BUILD"
   git apply --3way \
     ~/assistent/hasee-tx9-ubuntu-fix/patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch
   ```
3. Если `git apply` не применился из-за изменений в
   `FanControlTuxedoIO.ts`, перенесите вручную блок чтения `coretemp` из
   патча в метод `getFanTemperature()` (это небольшой фрагмент в начале
   метода).
4. Собрать и установить командами выше.

Быстрый откат:

```bash
./install-tcc-tempfix.sh --rollback
```

Вручную:

```bash
D=/opt/tuxedo-control-center/resources/dist/tuxedo-control-center/data/service
sudo install -m 755 "$D/tccd.bak.YYYY-MM-DD" "$D/tccd"
sudo systemctl restart tccd
```

Патч меняет только `tccd`; GUI (`app.asar`) остаётся официальным.

---

## 6. Известные ACPI/прошивочные особенности

Кратко:

- **Крышка**: в DSDT `LIDF` никогда не устанавливается, а `_Q0D`/`_Q15`
  не делают `Notify(LID0)` — только `_Q1B`. Это причина, по которой нужен
  polling-сервис.
- **Термозона `TZ0`**: отсутствует `_AL0`; ядро пишет
  `_AL0 evaluation failure`. Вентиляторы работают через EC/TCC, не через ACPI.
- **USB-C/Thunderbolt**: в `_Q62` неверный путь `^^^^UBTC` (должно быть
  `^^^UBTC`); `iasl` сообщает «too many parent prefixes».
- **Wi-Fi regulatory**: `cfg80211.ieee80211_regdom=00`; в логах
  `regulatory prevented using AP config, downgraded`. Лечится
  `sudo iw reg set RU` или параметром ядра `cfg80211.ieee80211_regdom=RU`.
- **Power**: `thermald --adaptive`, `tccd` и `power-profiles-daemon`
  активны одновременно — известный конфликт Clevo/TUXEDO.

Подробный разбор, таблица известных проблем и ссылки:
[docs/acpi-notes.md](docs/acpi-notes.md).

---

## English summary

Fixes and tweaks for Hasee TX9 / Clevo N960Kx on Ubuntu 24.04:

0. **PCIe ASPM + TUXEDO VRAM** — `pcie_aspm=off` (Clevo freeze workaround)
   and the TUXEDO `tuxedo-fix-nvidia-preserve-vram-suspend` package; the
   script bootstraps the TUXEDO repository if it is missing.
1. **Sound after suspend** — the Intel HDA reset is run in a detached
   `systemd-run --no-block` unit, so a hung `snd_hda_intel` cannot block the
   resume pipeline (which otherwise leaves NetworkManager asleep and Wi-Fi
   dead). The `.deb` 1.1 includes the NetworkManager resume guard; the script
   adds it with `--with-nm`.
2. **Slow login** — the internal panel EDID is cached via
   `drm.edid_firmware`, and the first two Intel USB-C DP outputs are disabled
   with `video=<connector>:d`. Connector names are auto-detected from
   `/sys/class/drm` because they shift with driver load order (eDP-1/DP-1/DP-2
   on kernel 7.0.0-44 became eDP-2/DP-5/DP-6 on 7.0.0-56). This removes the
   repeated EDID/AUX timeouts during Xorg startup.
3. **Lid close does not suspend** — a small `lid-suspend.service` polls the
   ACPI lid state (`/proc/acpi/button/lid/*/state`) and calls
   `systemctl suspend`; it auto-detects the lid path and disables an old
   `monitor-lid.service` to avoid double suspend.
4. **Docker at boot** — `docker.service` and `containerd.service` are
   disabled; `docker.socket` stays enabled for on-demand start.
5. **TCC CPU/GPU temperatures** — the stock `tccd` reads only `temp2` from
   Clevo `FANINFO`; on N960Kx the CPU temperature is in `byte1`, so TCC shows
   `0 °C` and drives the fans to 100%. The patch reads the CPU package sensor
   from `coretemp`; run `./install-tcc-tempfix.sh` to rebuild/install it.
   Manual instructions are in section 5; the patch is
   `patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch`.

All kernel-related fixes survive kernel updates: the login fix uses
`/etc/default/grub.d/` plus an initramfs hook, and the sound/lid fixes use
systemd units/hooks that are not kernel-version-specific. The TCC patch is
the exception: `apt upgrade tuxedo-control-center` overwrites `tccd`, so it
must be rebuilt after each TCC update (section 5).

See [docs/applied-fixes.md](docs/applied-fixes.md) for the exact configuration
applied on this laptop and [docs/acpi-notes.md](docs/acpi-notes.md) for the
ACPI findings (lid `_Q0D`/`_Q15`, missing `_AL0`, `_Q62` UBTC path,
regulatory domain, power-manager conflict).

Install:

```bash
sudo ./install-prereqs.sh
sudo apt install ./sound-fix_1.1_all.deb
sudo apt install ./login-fix_1.1_all.deb
sudo apt install ./lid-suspend_1.0_all.deb
sudo ./docker-off.sh
# optional: patched tccd for TCC CPU/GPU temperatures
./install-tcc-tempfix.sh
# or run the corresponding install-*.sh scripts
```

Rollback:

```bash
sudo apt remove hasee-tx9-sound-fix login-fix hasee-tx9-lid-suspend
sudo ./docker-off.sh --enable
sudo ./install-prereqs.sh --uninstall
sudo apt remove tuxedo-fix-nvidia-preserve-vram-suspend   # optional
```
