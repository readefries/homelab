// Replacement for @jupiterpi/node-keyring on FreeBSD.
//
// @jupiterpi/node-keyring is a native (napi-rs) addon that @filen/cli depends on.
// It has no FreeBSD binary published (its napi.targets list only covers
// Windows/macOS/Linux), so the real module throws "Cannot find native binding"
// as soon as it is required — crashing @filen/cli before it can even print --help.
//
// Even a FreeBSD native build wouldn't help in this jail: the underlying Rust
// `keyring` crate has no FreeBSD backend at all, and its Linux backend requires a
// running D-Bus + secret-service daemon (gnome-keyring/kwallet), which a headless
// jail doesn't have and shouldn't need.
//
// @filen/cli only uses this module to persist a single local encryption key (used
// to encrypt its on-disk ".filen-cli-auth-config" cache) under the service name
// "filen-cli" — not to store the actual Filen account credentials (those come from
// FILEN_EMAIL/FILEN_PASSWORD via filen-sync-wrapper.sh). A simple file-backed store
// on the jail's own filesystem is an acceptable, portable substitute here.
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

const storeFile = process.env.FILEN_KEYRING_SHIM_FILE
  || path.join(os.homedir(), '.filen-keyring-shim.json');

function loadStore() {
  try {
    return JSON.parse(fs.readFileSync(storeFile, 'utf8'));
  } catch {
    return {};
  }
}

function saveStore(store) {
  fs.writeFileSync(storeFile, JSON.stringify(store, null, 2), { mode: 0o600 });
  fs.chmodSync(storeFile, 0o600);
}

function key(service, account) {
  return `${service}\u0000${account}`;
}

function getPassword(service, account) {
  const value = loadStore()[key(service, account)];
  return value === undefined ? null : value;
}

function setPassword(service, account, password) {
  const store = loadStore();
  store[key(service, account)] = password;
  saveStore(store);
}

function deletePassword(service, account) {
  const store = loadStore();
  const k = key(service, account);
  const existed = k in store;
  delete store[k];
  saveStore(store);
  return existed;
}

module.exports = { getPassword, setPassword, deletePassword };
