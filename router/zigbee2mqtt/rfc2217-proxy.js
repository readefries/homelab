// RFC 2217 (telnet COM-PORT) -> plain TCP proxy for the ConBee II on the RB5009.
//
// RouterOS publishes a USB serial port with /port remote-access, but only speaks
// RFC 2217: it ignores what a client writes until the client has announced the
// COM-PORT option, and it doubles every 0xFF byte (telnet IAC). Zigbee2MQTT's deconz
// adapter can open `tcp://host:port`, but that is a raw socket with neither. This
// listens on 127.0.0.1:7003 as a raw socket, does the one-line handshake upstream and
// escapes/unescapes IAC in both directions. Line speed is set on the router
// (/port set usb2 baud-rate=115200), so no COM-PORT subnegotiation is needed.
//
// One client at a time (Z2M). When either side closes, the other is closed too and
// Z2M exits and is restarted by the container's restart policy.
'use strict';
const net = require('net');

const LISTEN_HOST = process.env.PROXY_LISTEN_HOST || '127.0.0.1';
const LISTEN_PORT = Number(process.env.PROXY_LISTEN_PORT || 7003);
const UP_HOST = process.env.PROXY_UPSTREAM_HOST || '172.16.3.254';
const UP_PORT = Number(process.env.PROXY_UPSTREAM_PORT || 7002);

const IAC = 255, DONT = 254, DO = 253, WONT = 252, WILL = 251, SB = 250, SE = 240;
const COM_PORT = 44;
const log = (...a) => console.log('[rfc2217-proxy]', ...a);

// Streaming telnet decoder: returns the data bytes and the replies to send back.
function makeDecoder() {
  let state = 'data'; // data | iac | opt | sb | sb_iac
  let verb = 0;
  return function decode(chunk) {
    const data = [];
    const reply = [];
    for (const b of chunk) {
      switch (state) {
        case 'data':
          if (b === IAC) state = 'iac'; else data.push(b);
          break;
        case 'iac':
          if (b === IAC) { data.push(IAC); state = 'data'; }
          else if (b === SB) state = 'sb';
          else if (b === DO || b === DONT || b === WILL || b === WONT) { verb = b; state = 'opt'; }
          else state = 'data'; // NOP, GA, ...: ignore
          break;
        case 'opt':
          // We offered WILL COM-PORT ourselves; refuse anything else the server asks for.
          if (verb === DO && b !== COM_PORT) reply.push(IAC, WONT, b);
          else if (verb === WILL) reply.push(IAC, DONT, b);
          state = 'data';
          break;
        case 'sb': // subnegotiation (the COM-PORT notifications): skip to IAC SE
          if (b === IAC) state = 'sb_iac';
          break;
        case 'sb_iac':
          state = b === SE ? 'data' : 'sb';
          break;
      }
    }
    return { data: Buffer.from(data), reply: Buffer.from(reply) };
  };
}

const escapeIac = (buf) => {
  if (!buf.includes(IAC)) return buf;
  const out = [];
  for (const b of buf) { out.push(b); if (b === IAC) out.push(IAC); }
  return Buffer.from(out);
};

let active = null;
const server = net.createServer((client) => {
  if (active) { log('second client refused'); client.destroy(); return; }
  active = client;
  client.setNoDelay(true);
  const up = net.connect(UP_PORT, UP_HOST);
  up.setNoDelay(true);
  up.setKeepAlive(true, 10000);
  const decode = makeDecoder();
  let ready = false;
  const pending = [];

  up.on('connect', () => {
    log(`connected to ${UP_HOST}:${UP_PORT}`);
    up.write(Buffer.from([IAC, WILL, COM_PORT]));
    ready = true;
    for (const c of pending) up.write(escapeIac(c));
    pending.length = 0;
  });
  up.on('data', (chunk) => {
    const { data, reply } = decode(chunk);
    if (reply.length) up.write(reply);
    if (data.length) client.write(data);
  });
  client.on('data', (chunk) => (ready ? up.write(escapeIac(chunk)) : pending.push(chunk)));

  const close = (why) => (err) => {
    if (err) log(`${why}: ${err.message}`);
    up.destroy();
    client.destroy();
  };
  up.on('error', close('upstream'));
  client.on('error', close('client'));
  up.on('close', close('upstream closed'));
  client.on('close', () => { active = null; close('client closed')(); });
});
server.listen(LISTEN_PORT, LISTEN_HOST, () => log(`listening on ${LISTEN_HOST}:${LISTEN_PORT} -> ${UP_HOST}:${UP_PORT}`));
