// Shared by index.html and trades.html - edit accounts, currency and file prefix here only.
// Each account reads HFS_TradeCloseLog_<key>.csv and HFS_OpenTrades_<key>.csv,
// which the MT5 publisher (HFS_Publisher.mq5) writes with the same key.
const ACCOUNTS = [
    { key: 'Acc1', label: 'Account 1 (Main)' },
    { key: 'Acc2', label: 'Account 2' }
];
const CURRENCY = '$';            // e.g. 'R' for a rand account
const FILE_PREFIX = 'HFS';

// Browser storage can be blocked; never let that break the page.
function safeGet(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }
function safeSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }

