# Check VM Network Interface Renaming

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/2c7a763a-66e7-47c1-91ba-eb13699199a2>

Conversation date: 2026-10-30 (UTC). This is a historical Q&A record.
Questions are reproduced with minor whitespace cleanup; large diagnostic pastes are
summarized where noted. Answers are the last assistant reply before the next
request; intermediate progress updates are omitted. Commands and completion claims
reflect that point in the conversation, not a fresh verification.

Read the [current guides](../README.md) before using historical commands.
In particular, database logins now use `NAME_user`, PHP requires a version and
uses `--require-all` for strict checking, and NGINX/MySQL use vendor repositories.
Older claims about repository remotes, privacy, packages and test results describe
what was reported then. Attachments are referenced, not copied; credential-bearing
attachment contents are excluded.

## 1. Question or request

does the provision script change the name of the ethner device of the vm to be eth0?

### Answer received

No. [scripts/provision.sh](../../scripts/provision.sh) leaves the VM’s Ethernet interface name unchanged. It doesn’t configure interface renaming through Netplan, udev, or kernel boot parameters, so it won’t force the device to be named `eth0`.
