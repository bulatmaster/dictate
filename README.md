# Диктовалка (dictate)

Голосовой ввод для Linux/GNOME на Wayland. Нажал `Ctrl+Alt+D` — говоришь, нажал ещё
раз — распознанный текст сам вставляется в то окно, где стоит курсор.
Распознавание локальное (whisper.cpp на CPU), в облако ничего не уходит.

## Как это работает

Всё держится на двух файлах:

| Файл | Что делает |
|---|---|
| `bin/dictate` | bash-скрипт, вся логика. Вешается на `Ctrl+Alt+D`, работает как переключатель |
| `bin/dictate-overlay` | Python/GTK3 «пилюля» внизу экрана: показывает состояние. Висит в автозапуске |

### Цикл одного нажатия

1. **Первое нажатие.** `dictate` видит, что PID-файла нет → запускает
   `pw-record --rate 16000 --channels 1 --format s16` в
   `$XDG_RUNTIME_DIR/dictate/rec.wav`, кладёт PID в `rec.pid`, пикает звуком и шлёт
   оверлею состояние `recording`. Жёсткий предел записи — `timeout 300` секунд.
2. **Второе нажатие.** Тот же скрипт видит живой PID → сразу переключает пилюлю в
   `processing` (это делается **до** остановки записи, чтобы UI реагировал мгновенно),
   шлёт `SIGINT` в `pw-record`, ждёт до 2 с, при необходимости добивает `SIGKILL`.
3. **Проверка.** Если WAV меньше 16000 байт (~0.5 с) — «слишком короткая запись», выход.
4. **Распознавание.** `whisper-cli -l auto -nt`, вывод склеивается в одну строку,
   из неё вычищаются `[...]`, `(...)` и лишние пробелы.
5. **Контроль языка.** Из stderr whisper вытаскивается `auto-detected language: xx`.
   Если язык не входит в `ru en` — распознаём заново принудительно на `ru`.
   Это лечит случаи, когда whisper на коротких фразах «слышит» польский/белорусский.
6. **Фильтр галлюцинаций.** Отбрасываются типовые артефакты whisper на тишине:
   «субтитры», «редактор субтитров», «продолжение следует», «DimaTorzok»,
   «подписывайтесь», «thanks for watching», «subscribe», а также текст из 0–1 символа.
7. **Вставка.** Текущий буфер обмена сохраняется (`wl-paste -n`), текст кладётся через
   `wl-copy`, `ydotool key` эмулирует `Ctrl+Shift+V` (скан-коды `29:1 42:1 47:1 47:0 42:0 29:0`),
   через 0.6 с старый буфер возвращается на место. Если `ydotool` не сработал — текст
   просто остаётся в буфере, и пилюля пишет «в буфере: …».

`Ctrl+Shift+V` выбран потому, что он вставляет как обычный текст и работает в терминалах,
где обычный `Ctrl+V` занят.

### Оверлей

`dictate-overlay` — GTK3-окно типа `POPUP`, поднятое через **XWayland**
(`GDK_BACKEND=x11`), с `override_redirect` и пустым input-регионом. Из-за этого оно:

* всегда поверх других окон,
* **не забирает фокус клавиатуры** — поэтому вставка попадает туда, куда вы печатали,
* пропускает клики насквозь.

Рисуется вручную на cairo: скруглённая тёмная пилюля, 5 «столбиков» эквалайзера
(случайная анимация в записи, синусоида при распознавании), заголовок и подпись через Pango.

Связь скрипта с оверлеем — именованный канал (FIFO)
`$XDG_RUNTIME_DIR/dictate/overlay.fifo`. Формат строки: `состояние<TAB>текст`.
Состояния: `recording`, `processing`, `done`, `error`, `hide`, `quit`.
Оверлей держит FIFO открытым в режиме `O_RDWR`, чтобы не ловить EOF, когда писатель
закрылся. Скрипт пишет в FIFO через `timeout 0.5`, а если оверлея нет вовсе — молча
падает на обычные `notify-send`-уведомления, так что диктовка работает и без пилюли.

### Схема

```
Ctrl+Alt+D ──> dictate ──┬─(1-е)─> pw-record ──> rec.wav
                         │
                         └─(2-е)─> whisper-cli ──> фильтры ──> wl-copy ──> ydotool Ctrl+Shift+V
                                                                              │
                          overlay.fifo <── состояния ────────────────────────┘
                                │
                         dictate-overlay (GTK3/XWayland, поверх всех окон)
```

### Что ещё должно работать в системе

* `ydotoold` — демон, от имени которого эмулируются нажатия клавиш. Запускается как
  **user-сервис** из `systemd/ydotoold.service` с сокетом `%t/.ydotool_socket`
  (= `/run/user/UID/.ydotool_socket`) — ровно тот путь, который `dictate` ждёт в
  `YDOTOOL_SOCKET`. Штатный юнит `/usr/lib/systemd/user/ydotool.service` из пакета
  **не используется** (он не задаёт путь сокета), он остаётся выключенным.
* `udev/60-ydotool-uinput.rules` — даёт пользователю сессии доступ к `/dev/uinput`
  через `TAG+="uaccess"`, без него ydotoold не сможет создать виртуальную клавиатуру.

## Установка на новой машине

```bash
git clone https://github.com/bulatmaster/dictate.git
cd dictate
./install.sh
```

`install.sh` проверит зависимости, положит скрипты в `~/.local/bin`, поставит udev-правило
(единственный шаг с `sudo`), включит `ydotoold`, пропишет автозапуск оверлея, скачает
модель и повесит `Ctrl+Alt+D` в GNOME (добавляя биндинг в список, не затирая существующие).

После установки нужно перелогиниться (или запустить оверлей вручную:
`GDK_BACKEND=x11 setsid ~/.local/bin/dictate-overlay &`).

### Зависимости

Arch:

```bash
sudo pacman -S whisper-cpp ydotool wl-clipboard pipewire-audio libnotify libpulse \
               python-gobject python-cairo gtk3 sound-theme-freedesktop
```

Debian/Ubuntu: те же компоненты (`ydotool`, `wl-clipboard`, `pipewire`, `libnotify-bin`,
`pulseaudio-utils`, `python3-gi`, `python3-gi-cairo`, `gir1.2-gtk-3.0`,
`sound-theme-freedesktop`), но `whisper.cpp` придётся собрать из исходников и положить
`whisper-cli` в `PATH`.

Модель: `ggml-small-q5_1.bin` (~190 МБ) из
<https://huggingface.co/ggerganov/whisper.cpp>, кладётся в
`~/.local/share/whisper-models/`. В git она не хранится.

## Настройки (переменные окружения)

Все читаются скриптом `dictate` при запуске, задавать удобнее прямо в команде биндинга.

| Переменная | По умолчанию | Смысл |
|---|---|---|
| `DICTATE_MODEL` | `~/.local/share/whisper-models/ggml-small-q5_1.bin` | путь к модели |
| `DICTATE_LANGS` | `ru en` | языки, которым доверяем при автоопределении |
| `DICTATE_FALLBACK` | `ru` | язык, на который переспрашиваем, если определился чужой |
| `DICTATE_THREADS` | `nproc` | потоков для whisper |
| `DICTATE_MAX_SECONDS` | `300` | предел длины записи |
| `DICTATE_PASTE_KEYS` | `29:1 42:1 47:1 47:0 42:0 29:0` | скан-коды вставки (Ctrl+Shift+V) |
| `DICTATE_SOUND` | `1` | звуковые сигналы |
| `DICTATE_OVERLAY` | `1` | `0` — только уведомления, без пилюли |
| `DICTATE_OVERLAY_BIN` | `~/.local/bin/dictate-overlay` | путь к оверлею |
| `YDOTOOL_SOCKET` | `$XDG_RUNTIME_DIR/.ydotool_socket` | сокет ydotoold |

Хотите модель поточнее — скачайте `ggml-medium-q5_0.bin` и укажите её в `DICTATE_MODEL`
(медленнее, но точнее); `ggml-base-q5_1.bin` — наоборот, быстрее и грубее.

## Если что-то не работает

| Симптом | Куда смотреть |
|---|---|
| Текст в буфере, но не вставляется | `systemctl --user status ydotoold`, права на `/dev/uinput`, перелогиниться после udev-правила |
| Пилюля не появляется | `pgrep -f dictate-overlay`; запустить руками с `GDK_BACKEND=x11` и посмотреть ошибки; временно `DICTATE_OVERLAY=0` |
| «слишком короткая запись» | `pw-record` не пишет — проверить микрофон и `pactl info` |
| Мусорный текст вместо фразы | сработала галлюцинация whisper — список фильтров в `is_hallucination` в `bin/dictate` |
| Ошибки whisper | `cat $XDG_RUNTIME_DIR/dictate/whisper.err` |

Ручной запуск для отладки:

```bash
~/.local/bin/dictate      # первое нажатие — старт записи
~/.local/bin/dictate      # второе — распознать и вставить
```

## Требования

GNOME на Wayland (проверено на Arch, GNOME, PipeWire). На X11 всё тоже поедет, но
`wl-copy`/`wl-paste` нужно заменить на `xclip`, а вместо `ydotool` проще взять `xdotool`.
