echo "Stop the blinking text cursor in apps, so a still screen stays still"

# Leave a choice the user made alone; only GNOME's default changes.
if [[ $(gsettings get org.gnome.desktop.interface cursor-blink) == "true" ]]; then
  gsettings set org.gnome.desktop.interface cursor-blink false
fi
