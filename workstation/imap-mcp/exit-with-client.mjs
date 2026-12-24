// The server's IMAP connection keeps Node running after the MCP client is gone, and
// as PID 1 Node ignores SIGTERM. Without this every session leaves a container behind.
process.stdin.on('end', () => process.exit(0));
process.on('SIGTERM', () => process.exit(0));
