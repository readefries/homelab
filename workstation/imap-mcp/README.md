# Mail search for AI tools

[imap-mcp-server](https://github.com/nikolausm/imap-mcp-server) in a container, for
searching and reading mail from an MCP client on the laptop. It speaks stdio: the
client starts one container per session, nothing listens on a port.

It logs in as `readefries-mcp@xs4some.nl`, which Dovecot limits to reading (see
[`jails/mail/README.md`](../../jails/mail/README.md)). That mailbox also holds the
copies of Piter's and Hannah's mail. Whatever the tool opens goes to the AI provider,
login codes and password resets included.

## Install

The mail server must know the login first: deploy the `linux-edge` role.

```sh
podman build -t localhost/imap-mcp workstation/imap-mcp

# The password, from the vault, as a Podman secret:
cd jails/host-config/ansible
ansible -i inventory localhost -m debug -a 'var=mail_password_readefries_mcp'
read -rs PW && printf %s "$PW" | podman secret create imap-mcp-password - ; unset PW
```

For Claude Code:

```sh
claude mcp add --scope user mail -- podman run -i --rm --read-only --cap-drop=all \
  --security-opt=no-new-privileges --memory=512m --pids-limit=100 \
  --secret imap-mcp-password,type=env,target=IMAP_MCP_ACCOUNT_MAIL_IMAP_PASSWORD \
  localhost/imap-mcp
```

Other clients take the same command in their JSON configuration (`"command": "podman"`,
the rest as `"args"`).

## Limits

- Six tools: search, read, latest, list folders, find thread, download attachment.
- Attachments: the text of PDFs and the images themselves go to the AI. Other files are
  only saved inside the container and vanish with it.
- `imap_download_attachment` writes to any path it is given (upstream PR 204). Keep
  `--read-only` and mount no directories, so that it can only reach the tmpfs.
- Searching all folders skips Junk, Trash and Drafts unless asked otherwise.
- The container has normal outbound network access; rootless Podman has no simple
  filter for it. None of the six tools takes a host or URL.
- `npm audit` reports denial-of-service bugs in the HTML parser at this commit
  (upstream PR 249). They can hang or crash this container, hence the limits above.
