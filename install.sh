#!/usr/bin/env bash
# Установка диктовалки: скрипты, ydotoold, автозапуск оверлея, модель, горячая клавиша.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HOME/.local/bin"
MODEL_DIR="$HOME/.local/share/whisper-models"
MODEL_FILE="ggml-small-q5_1.bin"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL_FILE"
KEYBIND="<Control><Alt>d"          # диктовка
HISTORY_KEYBIND="<Control><Alt>v"  # окно с последними надиктованными текстами

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# --- 1. системные зависимости -------------------------------------------------
say "Проверяю зависимости"
missing=()
for c in ffmpeg curl whisper-cli ydotool ydotoold pw-record wl-copy wl-paste notify-send paplay python3; do
  command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
python3 - <<'PY' 2>/dev/null || missing+=("python-gobject/python-cairo")
import gi, cairo
gi.require_version("Gtk", "3.0")
gi.require_version("PangoCairo", "1.0")
from gi.repository import Gtk, PangoCairo
PY
if [ ${#missing[@]} -gt 0 ]; then
  echo "Не хватает: ${missing[*]}"
  echo
  echo "Arch/Manjaro:"
  echo "  sudo pacman -S ffmpeg whisper-cpp ydotool wl-clipboard pipewire-audio libnotify libpulse \\"
  echo "                 python-gobject python-cairo gtk3 sound-theme-freedesktop"
  echo "Debian/Ubuntu: ffmpeg ydotool wl-clipboard pipewire libnotify-bin pulseaudio-utils \\"
  echo "                 python3-gi python3-gi-cairo gir1.2-gtk-3.0 sound-theme-freedesktop"
  echo "  (whisper.cpp в репозиториях Debian/Ubuntu нет — собрать из исходников,"
  echo "   бинарь whisper-cli положить в PATH)"
  exit 1
fi

# --- 2. скрипты ---------------------------------------------------------------
say "Ставлю скрипты в $BIN"
mkdir -p "$BIN"
install -m 755 "$REPO/bin/dictate"         "$BIN/dictate"
install -m 755 "$REPO/bin/dictate-overlay" "$BIN/dictate-overlay"
install -m 755 "$REPO/bin/dictate-history" "$BIN/dictate-history"

# --- 3. udev-правило на /dev/uinput (единственный шаг с sudo) ------------------
if [ ! -e /etc/udev/rules.d/60-ydotool-uinput.rules ]; then
  say "Ставлю udev-правило для /dev/uinput (нужен sudo)"
  sudo install -m 644 "$REPO/udev/60-ydotool-uinput.rules" /etc/udev/rules.d/60-ydotool-uinput.rules
  sudo udevadm control --reload
  sudo udevadm trigger --subsystem-match=misc --name-match=uinput
else
  say "udev-правило уже стоит"
fi

# --- 4. демон ydotoold ---------------------------------------------------------
say "Включаю ydotoold (user-сервис)"
mkdir -p "$HOME/.config/systemd/user"
install -m 644 "$REPO/systemd/ydotoold.service" "$HOME/.config/systemd/user/ydotoold.service"
systemctl --user daemon-reload
systemctl --user enable --now ydotoold.service

# --- 5. автозапуск оверлея -----------------------------------------------------
say "Прописываю автозапуск оверлея"
mkdir -p "$HOME/.config/autostart"
sed "s|__BIN__|$BIN|g" "$REPO/autostart/dictate-overlay.desktop" \
  > "$HOME/.config/autostart/dictate-overlay.desktop"

# --- 6. модель whisper ---------------------------------------------------------
mkdir -p "$MODEL_DIR"
if [ -s "$MODEL_DIR/$MODEL_FILE" ]; then
  say "Модель уже на месте: $MODEL_DIR/$MODEL_FILE"
else
  say "Качаю модель (~190 МБ)"
  curl -fL --progress-bar -o "$MODEL_DIR/$MODEL_FILE.part" "$MODEL_URL"
  mv "$MODEL_DIR/$MODEL_FILE.part" "$MODEL_DIR/$MODEL_FILE"
fi

# --- 6b. ключ Groq (облачное распознавание) ----------------------------------
# Ключ живёт в rbw; dictate читает его копию из файла, чтобы не дёргать pinentry
# посреди диктовки. Без ключа диктовка просто работает локально.
GROQ_KEY_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/dictate/groq.key"
if [ -s "$GROQ_KEY_FILE" ]; then
  say "Ключ Groq уже на месте: $GROQ_KEY_FILE"
elif command -v rbw >/dev/null 2>&1 && key=$(rbw get groq-api-key 2>/dev/null) && [ -n "$key" ]; then
  say "Беру ключ Groq из rbw в $GROQ_KEY_FILE"
  mkdir -p "$(dirname "$GROQ_KEY_FILE")"
  (umask 077; printf '%s\n' "$key" > "$GROQ_KEY_FILE")
else
  say "Ключа Groq нет — распознавание будет только локальным"
  echo "  Чтобы включить облако: ключ с console.groq.com положить в rbw как groq-api-key"
  echo "  (или в $GROQ_KEY_FILE, chmod 600) и перезапустить install.sh"
fi

# --- 7. горячие клавиши GNOME ---------------------------------------------------
# bind_key ID NAME COMMAND BINDING — custom-keybinding в gsettings; путь
# добавляется в список, не затирая чужие биндинги, повторный запуск безопасен.
bind_key() {
  local id="$1" name="$2" cmd="$3" key="$4"
  local root=org.gnome.settings-daemon.plugins.media-keys
  local path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/$id/"
  local current; current=$(gsettings get $root custom-keybindings)
  if [[ "$current" != *"$path"* ]]; then
    if [[ "$current" == "@as []" || "$current" == "[]" ]]; then
      current="['$path']"
    else
      current="${current%]}, '$path']"
    fi
    gsettings set $root custom-keybindings "$current"
  fi
  gsettings set "$root.custom-keybinding:$path" name    "$name"
  gsettings set "$root.custom-keybinding:$path" command "$cmd"
  gsettings set "$root.custom-keybinding:$path" binding "$key"
}

if command -v gsettings >/dev/null 2>&1 && \
   gsettings list-schemas | grep -q '^org.gnome.settings-daemon.plugins.media-keys$'; then
  say "Вешаю $KEYBIND на dictate, $HISTORY_KEYBIND на dictate-history"
  bind_key dictate         'Dictate (voice input)' "$BIN/dictate"         "$KEYBIND"
  bind_key dictate-history 'Dictate (history)'     "$BIN/dictate-history" "$HISTORY_KEYBIND"
else
  say "GNOME не найден — повесьте $BIN/dictate на $KEYBIND и $BIN/dictate-history на $HISTORY_KEYBIND средствами своего DE"
fi

say "Готово. Оверлей стартует при следующем входе в сессию (или запустите вручную:"
echo "  GDK_BACKEND=x11 setsid $BIN/dictate-overlay &"
echo "Проверка: нажмите Ctrl+Alt+D, скажите фразу, нажмите ещё раз."
echo "Ctrl+Alt+V — окно с последними надиктованными текстами (Enter — вставить ещё раз)."
