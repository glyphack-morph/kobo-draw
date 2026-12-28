package main

import (
	"fmt"
	"io"
	"os"
	"strings"
)

type commandHelp struct {
	name  string
	usage string
	short string
	flags string
}

var commandHelps = []commandHelp{
	{
		name:  "run",
		usage: "kobodraw-hub run [flags]",
		short: "Start the hub and keep it running until you press Ctrl-C. The hub receives notes from paired tablets, saves them and serves the live page. Running kobodraw-hub with flags and no command does the same thing.",
		flags: "Flags: -data sets the data folder, -open opens the live page in your browser, and every option listed by config can be set for this run.",
	},
	{
		name:  "config",
		usage: "kobodraw-hub config [<option> [value] | -unset <option>]",
		short: "List every hub option with its current value and whether it came from a saved setting or the default. Give one option to print its value, give an option and value to save it, or use -unset to remove a saved value and return to the default. Restart a running hub after saving a setting.",
		flags: "Flags: -data selects the folder that holds config.json; -unset removes a saved option.",
	},
	{
		name:  "info",
		usage: "kobodraw-hub info -json [flags]",
		short: "Print the resolved hub settings as JSON, whether or not a hub is running. Use this when a script or Hammerspoon needs the addresses, data folder or other settings the hub will use.",
		flags: "Flags: -json is required, -data selects the data folder, and every hub option can be supplied as a flag to override its saved value.",
	},
	{
		name:  "status",
		usage: "kobodraw-hub status [flags]",
		short: "Ask a running hub for its ready text: the live page, the address to type into the tablet and the export folder. Exits with an error when the hub is not running.",
		flags: "Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.",
	},
	{
		name:  "pair",
		usage: "kobodraw-hub pair [flags]",
		short: "Open pairing for three minutes and wait for a tablet. Tap Pair with Mac on the tablet, then type the code it shows here. Press Enter on an empty line to decline the request.",
		flags: "Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.",
	},
	{
		name:  "tablets",
		usage: "kobodraw-hub tablets [flags]",
		short: "List tablets paired with this hub, including their ids and connection state when the hub is running. The saved list is shown when the hub is stopped.",
		flags: "Flags: -data selects the paired tablet list, and every hub option can be supplied to locate a running hub.",
	},
	{
		name:  "forget",
		usage: "kobodraw-hub forget [flags] <name-or-id>",
		short: "Remove a paired tablet by its name or id. Use tablets first to see the ids. When the hub is running, its connection to the tablet closes; when it is stopped, the saved list is updated.",
		flags: "Flags: -data selects the paired tablet list, and every hub option can be supplied to locate a running hub.",
	},
	{
		name:  "clean",
		usage: "kobodraw-hub clean [flags]",
		short: "Delete the picture files in the export folder's kobodraw-files that nothing in the vault links any more, such as those of a drawing you deleted. Only pictures the hub wrote go. A running hub does it; every hub also does it when it starts.",
		flags: "Flags: -data selects the local token folder, and every hub option can be supplied to locate the running hub.",
	},
	{
		name:  "token",
		usage: "kobodraw-hub token [-new] [flags]",
		short: "Print the local key used by the hub, Hammerspoon and the live page. Use -new to replace it; connected live pages and overlays will disconnect and read the new key when they reconnect.",
		flags: "Flags: -data selects the token folder; -new creates a replacement key.",
	},
	{
		name:  "reports",
		usage: "kobodraw-hub reports [-last | -open] [flags]",
		short: "List the newest reports received from tablets. Use -last to print the newest report, or -open to show the reports folder in Finder. Reads the folder directly, whether or not the hub is running.",
		flags: "Flags: -last prints the newest report text; -open opens the reports folder in Finder; -data and hub options select the resolved reports folder.",
	},
	{
		name:  "help",
		usage: "kobodraw-hub help [command | all | quickstart]",
		short: "Show help for one command, all commands and options, or the quick setup steps. Use help all for the complete command reference.",
		flags: "Arguments: a command name, all, or quickstart. With no argument, show the command list.",
	},
}

const quickstart = `Start the hub. It runs until you press Ctrl-C:
  kobodraw-hub run
Choose where the notes are written (once):
  kobodraw-hub config export "$HOME/Kobo notes"
Pair the Kobo (once), in a second terminal while the hub runs:
  kobodraw-hub pair
  then on the Kobo: Draw > Settings > Mac > Pair with Mac, and type the code it shows here
Everything else: kobodraw-hub help
The screen overlay and drawing on the Mac screen need Hammerspoon 2; install it and run this installer again.
`

func usageText() string {
	var b strings.Builder
	b.WriteString("Usage:\n  kobodraw-hub [flags]\n")
	for _, command := range commandHelps {
		fmt.Fprintf(&b, "  %s\n", command.usage)
	}
	b.WriteString("\nRun a command with -h to show its help.\n")
	return b.String()
}

func commandHelpText(name string) (string, bool) {
	if name == "" {
		return usageText(), true
	}
	if name == "all" {
		return allHelpText(), true
	}
	if name == "quickstart" {
		return quickstart, true
	}
	for _, command := range commandHelps {
		if command.name != name {
			continue
		}
		text := formatCommandHelp(command)
		if name == "run" {
			text += "\n" + optionTable()
		}
		return text, true
	}
	return "", false
}

func formatCommandHelp(command commandHelp) string {
	return fmt.Sprintf("Usage: %s\n\n%s\n\n%s\n", command.usage, command.short, command.flags)
}

func allHelpText() string {
	var b strings.Builder
	b.WriteString(usageText())
	b.WriteString("\nCommands\n\n")
	for _, command := range commandHelps {
		b.WriteString(formatCommandHelp(command))
		b.WriteByte('\n')
	}
	b.WriteString(optionTable())
	return b.String()
}

// optionTable lists every hub option with its default and help, for help
// all and run -h.
func optionTable() string {
	var b strings.Builder
	b.WriteString("Options\n\n")
	fmt.Fprintf(&b, "%-16s %-24s %s\n", "name", "default", "help")
	for _, o := range options {
		fmt.Fprintf(&b, "%-16s %-24s %s\n", o.name, o.def(), o.help)
	}
	return b.String()
}

func helpCommand(args []string) error { return helpCommandTo(args, os.Stdout) }

func helpCommandTo(args []string, out io.Writer) error {
	if len(args) > 1 {
		return fmt.Errorf("help takes at most one command name")
	}
	name := ""
	if len(args) == 1 {
		name = args[0]
		if name == "-h" || name == "--help" {
			name = "help"
		}
	}
	text, ok := commandHelpText(name)
	if !ok {
		return fmt.Errorf("unknown command %q; run kobodraw-hub help", name)
	}
	_, err := io.WriteString(out, text)
	return err
}
