# Hasee TX9 / Clevo N960Kx — звук после сна

Фикс для Ubuntu, который убирает зависание при выходе из сна и возвращает
звук после resume.

## Проблема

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
- следующий уход в сон падает с `There's already a shutdown or sleep operation in progress`.

## Решение

Hook `99_restart_sound` больше не выполняет сброс HDA синхронно. Он запускает
его **отдельным transient-юнитом**:

```sh
systemd-run --no-block --collect /bin/sh -c '...remove...rescan...'
```

Поэтому даже если `snd_hda_intel` снова зависнет, resume завершится,
NetworkManager проснётся, а звук будет восстановлен отдельно.

Дополнительно можно поставить `zz-nm-resume` — страховку: если
NetworkManager всё же остался в `asleep`, он перезапускается через 10 секунд
после resume.

Адрес Intel HDA определяется автоматически (на TX9 это `0000:00:1f.3`).

## Установка

### .deb (рекомендуется)

```bash
sudo apt install ./sound-fix_1.0_all.deb
```

### Скриптом

```bash
sudo ./install-sound-fix.sh
```

Перезагрузка не нужна — hook читается при следующем сне.

Варианты:

```bash
sudo ./install-sound-fix.sh --with-nm    # + страховка NetworkManager
sudo ./install-sound-fix.sh --dry-run    # показать, что будет сделано
sudo ./install-sound-fix.sh --uninstall  # удалить хуки
```

## Проверка

Уйти в сон и проснуться:

```bash
systemctl suspend
```

После пробуждения:

```bash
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

## Откат

```bash
sudo apt remove hasee-tx9-sound-fix
# или
sudo ./install-sound-fix.sh --uninstall
```

Перед установкой существующие хуки сохраняются в
`/root/sound-fix-backups/<дата-время>/`.

## Важно

- Hook кладётся в `/usr/lib/systemd/system-sleep/` — это стандартное место
  для systemd-sleep-скриптов. Он **не привязан к версии ядра** и переживает
  обновления.
- Адрес HDA определяется по `class=0x040300`, `vendor=0x8086`. Если на другой
  машине контроллер другой — скрипт его найдёт; если Intel HDA нет, установка
  прервётся без изменений.
- Сброс HDA — это воркэраунд. Если после обновления ядра звук после сна
  работает и без него, hook можно удалить.
- `zz-nm-resume` не обязателен: сам по себе неблокирующий `99_restart_sound`
  уже не мешает NetworkManager проснуться.

## English summary

On Hasee TX9 / Clevo N960Kx, audio may be dead after resume. The usual
workaround (remove/rescan the Intel HDA PCI device in a systemd-sleep hook)
can hang in `snd_card_free()` and block the whole resume, leaving
NetworkManager asleep and Wi-Fi dead. This package runs the HDA reset in a
detached `systemd-run --no-block` unit, so a hung driver cannot block resume.
An optional NetworkManager resume guard is available with `--with-nm`.

Install: `sudo apt install ./sound-fix_1.0_all.deb` (or run the script).
No reboot required. Rollback: `sudo apt remove hasee-tx9-sound-fix`.
