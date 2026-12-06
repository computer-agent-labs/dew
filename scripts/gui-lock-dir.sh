# Sourced (zsh) by the scripts that share the Mac's GUI queue: where it lives, worked out once.
#   DEW_GUI_HOME   the Mac's folder for the queue and its markers (.gui-paused, .e2e-background):
#                  ${XDG_STATE_HOME:-~/.local/state}/dew-gui.
#   GUI_LOCK_DIR   the queue's folder: DEW_GUI_LOCK_DIR, else DEW_GUI_HOME.
DEW_GUI_HOME="${XDG_STATE_HOME:-$HOME/.local/state}/dew-gui"
GUI_LOCK_DIR="${DEW_GUI_LOCK_DIR:-$DEW_GUI_HOME}"
