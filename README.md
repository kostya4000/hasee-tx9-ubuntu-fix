# Hasee TX9 / Clevo N960Kx — Ubuntu fixes

Два независимых фикса для Ubuntu 24.04 (проверено на Hasee TX9 / Clevo N960Kx,
ядро 7.0.0-44):

1. [Звук после сна](#1-звук-после-сна) — зависание resume, звук и Wi-Fi после пробуждения.
2. [Долгий вход после пароля](#2-долгий-вход-после-пароля) — 20–30 секунд до рабочего стола.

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

Опционально ставится `zz-nm-resume` — страховка: если NetworkManager всё же
остался в `asleep`, он перезапускается через 10 секунд после resume.

Адрес Intel HDA определяется автоматически (на TX9 это `0000:00:1f.3`).

### Установка

```bash
# .deb (рекомендуется)
sudo apt install ./sound-fix_1.0_all.deb

# или скриптом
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
2. **Неиспользуемые USB-C/Thunderbolt DP-выходы Intel** `DP-1` и `DP-2`
   давали по **32 AUX-таймаута** (~0.67 с каждый) при каждом опросе.

NVIDIA и физические HDMI/mini-DP здесь ни при чём: все 10 выходов NVIDIA
опрашиваются за ~5 мс.

### Решение

1. EDID панели кэшируется в `/lib/firmware/edid/panel.bin`, в cmdline
   добавляется:

   ```
   drm.edid_firmware=eDP-1:edid/panel.bin
   ```

2. Неиспользуемые выходы Intel отключаются:

   ```
   video=DP-1:d video=DP-2:d
   ```

Оба параметра лежат в `/etc/default/grub.d/`, плюс ставится hook для
initramfs — поэтому фикс **автоматически переживает обновления ядра**.

### Установка

```bash
# .deb (рекомендуется)
sudo apt install ./login-fix_1.0_all.deb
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
  Intel, ставьте с `--no-video`: иначе `DP-1`/`DP-2` будут отключены.
  HDMI и оба mini-DP (на NVIDIA) не затрагиваются.
- EDID считывается с текущей панели при установке. Если панель/ноутбук другой,
  скрипт попробует найти подключённый `eDP-*`; при отсутствии EDID EDID-часть
  пропускается с предупреждением.
- Параметры в `grub.d` применяются ко всем ядрам в меню GRUB.
- При установке ядра не через apt (ручная сборка) выполните
  `sudo update-initramfs -u -k all && sudo update-grub`.

---

## English summary

Two independent fixes for Hasee TX9 / Clevo N960Kx on Ubuntu 24.04:

1. **Sound after suspend** — the Intel HDA reset is run in a detached
   `systemd-run --no-block` unit, so a hung `snd_hda_intel` cannot block the
   resume pipeline (which otherwise leaves NetworkManager asleep and Wi-Fi
   dead). Optional NetworkManager resume guard: `--with-nm`.
2. **Slow login** — the internal panel EDID is cached via
   `drm.edid_firmware`, and unused Intel USB-C DP outputs are disabled with
   `video=DP-1:d video=DP-2:d`. This removes the repeated EDID/AUX timeouts
   during Xorg startup.

Both fixes use `/etc/default/grub.d/` + an initramfs hook (login) or
`systemd-sleep` hooks (sound), so they survive kernel updates.

Install:

```bash
sudo apt install ./sound-fix_1.0_all.deb
sudo apt install ./login-fix_1.0_all.deb
# or run the corresponding install-*.sh scripts
```

Rollback:

```bash
sudo apt remove hasee-tx9-sound-fix login-fix
```
