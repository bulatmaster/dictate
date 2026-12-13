# Dictate

Голосовой ввод для Linux с GNOME на Wayland. Нажмите **Ctrl+Alt+D**, произнесите фразу и нажмите сочетание ещё раз. Dictate распознает запись и вставит текст в активное окно. После распознавания индикатор остаётся на экране 10 секунд. Кнопка **Копировать** помещает весь текст в буфер обмена. **Ctrl+Alt+V** открывает историю.

Для локального распознавания используется whisper.cpp. Если настроен ключ Groq, Dictate сначала отправляет запись в Groq и переключается на локальную модель при ошибке API или тайм-ауте. Записи с тишиной отбрасываются перед распознаванием. По умолчанию язык распознавания русский.

## Установка на Ubuntu 24.04 LTS

Выполняйте команды из терминала в графической сессии GNOME. Команда `echo "$XDG_SESSION_TYPE"` должна вывести `wayland`. Проверьте микрофон в настройках звука. Для установки системных пакетов и правила udev нужен `sudo`.

1. Установите зависимости. Пакеты `ydotool` и `ydotoold` находятся в компоненте [Universe](https://packages.ubuntu.com/noble/ydotoold).

   ```bash
   sudo apt update
   sudo apt install git curl cmake build-essential ffmpeg ydotool ydotoold \
     wl-clipboard pipewire-bin libnotify-bin pulseaudio-utils \
     python3-gi python3-gi-cairo gir1.2-gtk-3.0 sound-theme-freedesktop xwayland
   ```

   Если APT не находит пакеты из Universe, выполните `sudo add-apt-repository universe` и повторите установку.

2. Соберите [whisper.cpp](https://github.com/ggml-org/whisper.cpp) для CPU. Статическая сборка позволяет установить CLI одним файлом.

   ```bash
   git clone --depth 1 --branch v1.8.2 https://github.com/ggml-org/whisper.cpp.git
   cmake -S whisper.cpp -B whisper.cpp/build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
   cmake --build whisper.cpp/build --target whisper-cli --parallel 2
   sudo install -m 755 whisper.cpp/build/bin/whisper-cli /usr/local/bin/whisper-cli
   whisper-cli --help
   ```

3. Установите Dictate.

   ```bash
   git clone https://github.com/bulatmaster/dictate.git
   cd dictate
   ./install.sh
   ```

   Скрипт ставит команды в `~/.local/bin`, скачивает модель (~190 МБ), включает пользовательский сервис `ydotoold`, добавляет автозапуск индикатора и сочетания клавиш. Правило udev даёт активному локальному сеансу доступ к `/dev/uinput`, через который сервис эмулирует нажатие клавиш. Если установщик сообщает об отсутствии доступа, выйдите из сеанса GNOME, войдите снова и повторите `./install.sh`.

4. Откройте текстовый редактор и продиктуйте фразу. В истории клавиша **Enter** вставляет выбранный текст, а **Ctrl+Enter** копирует его в буфер обмена.

На Arch Linux зависимости можно поставить через `sudo pacman -S --needed git curl ffmpeg whisper-cpp ydotool wl-clipboard pipewire-audio libnotify libpulse python-gobject python-cairo gtk3 sound-theme-freedesktop xorg-xwayland`. Затем выполните шаги 3–4.

Для обновления выполните `git pull --ff-only` и `./install.sh` из каталога проекта.

## Как создать и подключить ключ Groq

1. Войдите в [Groq Console](https://console.groq.com/keys).
2. На странице **API Keys** нажмите **Create API Key**, задайте имя, например `dictate`, и скопируйте выданный ключ.
3. Выполните блок в Bash и вставьте ключ в приглашение. Ввод скрыт, ключ сохраняется с правами `600` вне репозитория.

   ```bash
   (
     set -e
     umask 077
     config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/dictate"
     mkdir -p "$config_dir"
     read -r -s -p 'Groq API key: ' key
     printf '\n'
     [ -n "$key" ]
     tmp=$(mktemp "$config_dir/groq.key.XXXXXX")
     trap 'rm -f -- "$tmp"' EXIT
     printf '%s\n' "$key" > "$tmp"
     mv -f -- "$tmp" "$config_dir/groq.key"
   )
   ```

Dictate прочитает ключ при следующем распознавании. При включённом облаке аудио передаётся в [Groq Speech to Text](https://console.groq.com/docs/speech-to-text). Для работы только на компьютере добавьте `DICTATE_CLOUD=off` в файл настроек.

## Распознавание аудиофайлов

```bash
~/.local/bin/dictate transcribe ./recording.m4a
DICTATE_CLOUD=off ~/.local/bin/dictate transcribe ./recording.wav
```

FFmpeg преобразует входной файл в WAV. Команда выводит текст в stdout, ошибки в stderr и возвращает ненулевой код при сбое. Графический сеанс, буфер обмена и история для этой команды не используются. Каждый вызов создаёт отдельный временный каталог.

## Настройки

Создайте файл `${XDG_CONFIG_HOME:-$HOME/.config}/dictate/config` и задайте в нём переменные в синтаксисе Bash, по одной на строку. Файл исполняется при запуске `dictate`, поэтому храните в нём только доверенные настройки.

| Переменная | По умолчанию | Назначение |
|---|---|---|
| `DICTATE_CLOUD` | `groq` | `off` включает только локальное распознавание |
| `DICTATE_GROQ_KEY_FILE` | `${XDG_CONFIG_HOME:-$HOME/.config}/dictate/groq.key` | Путь к файлу с ключом |
| `DICTATE_GROQ_RBW_ENTRY` | Пусто | Имя записи для импорта ключа из разблокированного rbw |
| `DICTATE_GROQ_MODEL` | `whisper-large-v3-turbo` | Облачная модель |
| `DICTATE_MODEL` | `~/.local/share/whisper-models/ggml-small-q5_1.bin` | Путь к локальной модели. В файле настроек используйте `$HOME` или абсолютный путь |
| `DICTATE_LANG` | `ru` | Код языка или `auto` |
| `DICTATE_LANGS`, `DICTATE_FALLBACK` | `ru en`, `ru` | Допустимые языки автоопределения и запасной язык для локальной модели |
| `DICTATE_THREADS` | Число доступных CPU | Потоки whisper.cpp |
| `DICTATE_MAX_SECONDS` | `300` | Предел записи с микрофона в секундах |
| `DICTATE_PASTE_KEYS` | `42:1 110:1 110:0 42:0` | Shift+Insert. Для Ctrl+V задайте `"29:1 47:1 47:0 29:0"` |
| `DICTATE_SOUND`, `DICTATE_OVERLAY` | `1` | Значение `0` выключает звуки или заменяет индикатор уведомлениями соответственно |
| `DICTATE_HISTORY_MAX` | `100` | Максимум записей в локальной истории |

Тексты диктовок хранятся в `${XDG_DATA_HOME:-$HOME/.local/share}/dictate/history.tsv`.

## Диагностика

| Симптом | Что проверить |
|---|---|
| Горячая клавиша не срабатывает | Проверьте пользовательские сочетания в настройках клавиатуры GNOME. Запустите `~/.local/bin/dictate` из терминала для проверки |
| Нет звука в записи | Проверьте выбранный источник звука и уровень сигнала в настройках GNOME |
| Текст не вставляется | Проверьте Shift+Insert в целевом приложении. Проверьте сервис командой `systemctl --user status ydotoold`, журнал командой `journalctl --user -u ydotoold -b` |
| Индикатор не появляется | Проверьте запуск командой `GDK_BACKEND=x11 ~/.local/bin/dictate-overlay` |
| Dictate переключается на локальную модель | После диктовки откройте `"$XDG_RUNTIME_DIR/dictate/cloud.err"`. HTTP 401 обычно указывает на проблему с ключом, HTTP 429 на лимит |
| Локальное распознавание завершилось ошибкой | После диктовки откройте `"$XDG_RUNTIME_DIR/dictate/whisper.err"`. Проверьте `whisper-cli --help` и наличие файла модели |

## Проверки для разработчиков

```bash
bash -n install.sh && bash -n bin/dictate
python3 -m unittest discover -s tests -v
```

Тесты подменяют внешние команды и проверяют распознавание файлов, переход на локальную модель и изоляцию параллельных вызовов.
