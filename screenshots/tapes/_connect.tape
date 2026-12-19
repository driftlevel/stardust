# Shared connect snippet — sourced into each tape via Source.
# Sets the canvas, opens an SSH session into the running stardust,
# and waits for the TUI to draw before recording resumes.
#
# Tapes that include this assume the env vars set by ../regen.sh:
#   $SSH_PORT, $CLIENT_KEY, $KNOWN_HOSTS

Set Shell bash
Set Width 1200
Set Height 800
Set FontSize 14
Set Padding 0
Set Theme "Tokyo Night Storm"
Set TypingSpeed 0ms

# Don't show the SSH command itself in the recording.
Hide
Type `ssh -F /dev/null -i $CLIENT_KEY -p $SSH_PORT -o UserKnownHostsFile=$KNOWN_HOSTS -o StrictHostKeyChecking=accept-new admin@127.0.0.1`
Enter
Sleep 800ms
Show
