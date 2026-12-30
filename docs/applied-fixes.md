# Что уже применено на этом ноутбуке

Дата: 2026-12-30
Модель: Hasee TX9 / Clevo N960Kx
BIOS: INSYDE 1.07.14 (2022-05-18)
ОС: Ubuntu 24.04.5 LTS, ядро 7.0.0-56-generic (на 7.0.0-44 имена
DRM-коннекторов Intel были другими — см. раздел 2)

Ниже — список фиксов, которые реально установлены на этой машине, и как их
воспроизвести на чистой системе.

## Сводка

| # | Фикс | Пакет / скрипт | Что делает | Статус |
|---|---|---|---|---|
| 0 | PCIe ASPM + TUXEDO VRAM | `install-prereqs.sh` | `pcie_aspm=off` + TUXEDO `tuxedo-fix-nvidia-preserve-vram-suspend` | применён |
| 1 | Звук после сна | `hasee-tx9-sound-fix 1.1` | HDA reset в detached `systemd-run` + NM resume guard | установлен |
| 2 | Долгий вход | `login-fix 1.1` | кэш EDID панели + отключение неиспользуемых Intel DP (имена определяются из `/sys/class/drm`) | установлен |
| 3 | Крышка не усыпляет | `hasee-tx9-lid-suspend 1.0` | polling ACPI lid + `systemctl suspend` | установлен |
| 4 | Docker не стартует | `docker-off.sh` | `docker.service`/`containerd.service` disabled, `docker.socket` enabled | применён |
| 5 | NetworkManager после сна | часть `hasee-tx9-sound-fix 1.1` | `zz-nm-resume`: если NM остался `asleep`, перезапуск | установлен |
| 6 | TCC температуры CPU/GPU | `install-tcc-tempfix.sh` + `patches/...` | патч `tccd`: CPU из `coretemp`, GPU из `FANINFO2` | применён |

## 0. PCIe ASPM и TUXEDO VRAM

Две базовые настройки, которые уже были на машине и теперь воспроизводятся
скриптом `install-prereqs.sh`:

- **`pcie_aspm=off`** — известный Clevo-воркэраунд от случайных зависаний
  (проблемы PCIe ASPM). На этой машине уже был в `/etc/default/grub`;
  скрипт добавляет его через `/etc/default/grub.d/10-pcie-aspm-off.cfg`,
  если параметра ещё нет.
- **`tuxedo-fix-nvidia-preserve-vram-suspend`** — пакет TUXEDO, добавляет
  в cmdline:
  ```
  nvidia.NVreg_PreserveVideoMemoryAllocations=1
  nvidia.NVreg_TemporaryFilePath=/var/tmp
  ```
  чтобы не было артефактов/глюков графики после suspend/resume. Если
  репозиторий TUXEDO не настроен, скрипт скачивает официальный
  `tuxedo-repository` и настраивает его.

Текущее состояние:

```
pcie_aspm=off                         (в /proc/cmdline)
tuxedo-fix-nvidia-preserve-vram-suspend 1.0.6 (installed)
/etc/default/grub.d/50-tuxedo-fix-nvidia-preserve-vram-suspend.cfg
```

Проверка:

```bash
cat /proc/cmdline | grep -o 'pcie_aspm=off'
cat /proc/cmdline | grep -o 'nvidia.NVreg_PreserveVideoMemoryAllocations=1'
dpkg -s tuxedo-fix-nvidia-preserve-vram-suspend | grep Version
```

## 1. Звук после сна

**Проблема:** после resume иногда пропадает звук; старый воркэраунд удалял
Intel HDA в `systemd-sleep` hook. Если `snd_hda_intel` зависал в
`snd_card_free()`, hook блокировал весь resume, NetworkManager не получал
`PrepareForSleep(false)`, Wi-Fi оставался «спящим», следующий suspend падал.

**Что сделано:**

- `/usr/lib/systemd/system-sleep/99_restart_sound` — сброс HDA
  (`0000:00:1f.3`) выполняется отдельным `systemd-run --no-block` юнитом.
- `/usr/lib/systemd/system-sleep/zz-nm-resume` — через 10 с после resume
  проверяет `nmcli -t -f STATE general`; если `asleep`, перезапускает
  NetworkManager.
- Пакет `hasee-tx9-sound-fix 1.1` ставит оба hook'а (в 1.1 `--with-nm`
  включён в postinst по умолчанию).
- Бэкапы старых hook'ов: `/root/sound-fix-backups/<дата>/`.

Проверка:

```bash
systemctl suspend
journalctl -b -1 | grep -E 'audio-resume|nm-resume'
journalctl -b -1 -u NetworkManager | grep 'sleep:'
```

## 2. Долгий вход (20–30 с после пароля)

**Причина:** полный `xrandr --query` занимал ~2.9–3.8 с, потому что:

- EDID встроенной панели перечитывался по DDC (~1.4 с на чтение);
- неиспользуемые Intel USB-C/Thunderbolt выходы давали по 32 AUX-таймаута
  (~0.67 с каждый).

Имена DRM-коннекторов Intel зависят от порядка загрузки `nvidia-drm`/`i915`.
На 7.0.0-44 это были `eDP-1` и `DP-1`/`DP-2`, а на 7.0.0-56 — уже `eDP-2`
и `DP-5`/`DP-6`. Старый `login-fix 1.0` продолжал подставлять старые имена,
поэтому после обновления ядра долгий вход вернулся.

**Что сделано:**

- `/lib/firmware/edid/panel.bin` — EDID панели;
- `/etc/default/grub.d/60-edid-panel.cfg` — сейчас
  `drm.edid_firmware=eDP-2:edid/panel.bin`;
- `/etc/initramfs-tools/hooks/edid-panel` — кладёт EDID в initramfs;
- `/etc/default/grub.d/61-disable-usbc-dp.cfg` — сейчас
  `video=DP-5:d video=DP-6:d`;
- пакет `login-fix 1.1`: имена коннекторов определяются из `/sys/class/drm`
  при установке, а не захардкожены.

Результат: `xrandr --query` ~0.2–0.3 с, вход после пароля ~5–6 с, userspace
при загрузке ~12.8 с. После обновления ядра/драйвера, меняющего нумерацию
коннекторов, перезапустите `sudo login-fix` и перезагрузитесь.

Проверка:

```bash
cat /proc/cmdline | grep -o 'drm.edid_firmware=[^ ]*'
cat /proc/cmdline | grep -o 'video=[^ ]*'
time xrandr --query
```

Важно: если используется USB-C-видео на Intel, ставьте `login-fix` с
`--no-video` (или уберите `61-disable-usbc-dp.cfg`).

## 3. Крышка не уходит в сон

**Причина:** ACPI/EC-баг. В DSDT `LIDF` никогда не устанавливается, а
`_Q0D`/`_Q15` (вероятные lid-события EC) уходят в `Notify(SLPB)` или
Windows-only `WNTY`, а не в `Notify(LID0)`. `Notify(LID0)` есть только в
`_Q1B`. Поэтому logind не видит закрытие крышки.

**Что сделано:**

- `/usr/local/sbin/lid-suspend` — polling `/proc/acpi/button/lid/*/state`,
  при `closed` вызывает `systemctl suspend`;
- `/etc/systemd/system/lid-suspend.service` — `Restart=on-failure`;
- старый ручной `monitor-lid.service` отключён;
- старые файлы сохранены в `/root/lid-suspend-backups/<дата>/`;
- пакет `hasee-tx9-lid-suspend 1.0`.

Проверка:

```bash
systemctl status lid-suspend.service
journalctl -t lid-suspend -b
# закрыть крышку, дождаться сна, открыть:
journalctl -b -1 | grep lid-suspend
```

## 4. Docker не стартует при загрузке

Docker не нужен при загрузке. Отключены `docker.service` и
`containerd.service`; `docker.socket` оставлен включённым, чтобы `docker`
мог поднять демон по требованию.

```bash
sudo ./docker-off.sh            # применить
sudo ./docker-off.sh --status   # статус
sudo ./docker-off.sh --enable   # вернуть автозапуск
```

Текущее состояние:

```
docker.service      disabled
containerd.service  disabled
docker.socket       enabled
```

Контейнеры, запущенные сейчас, продолжат работать до перезагрузки; после
неё Docker не стартует, пока его не запустить вручную.

## 5. TCC: температуры CPU/GPU

**Проблема:** после обновления TCC до 3.1.4 дашборд показывал `0 °C` для
CPU и не показывал dGPU; кулеры уходили в 100%.

**Причина:** официальный `tccd` читает только `temp2` из Clevo `FANINFO`.
На N960Kx EC отдаёт:

```text
Fan1 (CPU): 0x000130ff -> byte1=48 °C, byte2=1 °C
Fan2 (GPU): 0x002f01ff -> byte1=1 °C,  byte2=47 °C
Fan3:       0x00000100 -> byte1=1 °C,  byte2=0 °C
```

CPU-температура лежит в `byte1`, поэтому `tccd` получал `1 °C`, а
`getNumberTempsAvailable()` возвращал `0` — все датчики становились `0 °C`.

**Что сделано:** `tccd` 3.1.4 пересобран из исходников с патчем
`patches/tuxedo-control-center/n960kx-coretemp-3.1.4.patch`. Для
`fanIndex === 0` температура читается из `coretemp`, для GPU используется
штатный `FANINFO2`/`temp2`.

Установленный бинарник:

```text
/opt/tuxedo-control-center/resources/dist/tuxedo-control-center/data/service/tccd
```

Официальный 3.1.4 сохранён рядом:

```text
tccd.bak-20261207
```

Проверка: CPU-температура в TCC совпадает с `coretemp`, dGPU — с
`nvidia-smi`; на момент проверки было ~66–75 °C CPU и ~49 °C dGPU.

Пересборка и установка автоматизированы:

```bash
./install-tcc-tempfix.sh
```

После обновления TCC патч нужно применять заново — скрипт сам определит
новую версию, соберёт `tccd` и установит его. Ручной порядок действий —
в [README, раздел 5](../README.md#5-tcc-температуры-cpugpu).

## 6. Что осталось без изменений

- `tccd`, `thermald`, `power-profiles-daemon` все активны; это известный
  конфликт (см. [acpi-notes.md](acpi-notes.md)), но мы его не отключали.

## Как воспроизвести на чистой системе

```bash
sudo ./install-prereqs.sh
sudo apt install ./sound-fix_1.1_all.deb
sudo apt install ./login-fix_1.1_all.deb
sudo apt install ./lid-suspend_1.0_all.deb
sudo ./docker-off.sh
sudo reboot
```

Порядок не важен; `login-fix` и `sound-fix` пересобирают initramfs/GRUB,
поэтому после установки нужна перезагрузка. `lid-suspend` и `sound-fix`
начинают работать сразу (sound — со следующего сна).

TCC-патч ставится отдельно — пересборкой `tccd` по инструкции из
[README, раздел 5](../README.md#5-tcc-температуры-cpugpu).

## Откат

```bash
sudo apt remove hasee-tx9-sound-fix login-fix hasee-tx9-lid-suspend
sudo ./docker-off.sh --enable
sudo ./install-prereqs.sh --uninstall
sudo apt remove tuxedo-fix-nvidia-preserve-vram-suspend   # optional
sudo reboot
```

`login-fix`/`sound-fix`/`lid-suspend` postrm удаляют свои файлы; бэкапы
остаются в `/root/*-backups/`.
