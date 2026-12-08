'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

const storeFile = process.env.FILEN_KEYRING_SHIM_FILE ||
  path.join(os.homedir(), '.filen-keyring-shim.json');

function loadStore() {
  try {
    return JSON.parse(fs.readFileSync(storeFile, 'utf8'));
  } catch {
    return {};
  }
}

function saveStore(store) {
  fs.mkdirSync(path.dirname(storeFile), { recursive: true });
  fs.writeFileSync(storeFile, JSON.stringify(store, null, 2), { mode: 0o600 });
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
