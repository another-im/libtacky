/*
 * The notifier's test, run in node (Emscripten's output runs unchanged in a
 * Worker; node is simply the quickest place to assert on it).
 *
 * The third check is the one that decides the plan. A busy-wait would satisfy
 * "after fires" and "vwait returns"; only a JS timer that keeps ticking *while*
 * vwait is on the C stack shows that the thread was really handed back.
 */
const { default: createSpike } = await import(new URL(process.argv[2], `file://${process.cwd()}/`).href);

const log = [];
globalThis.spikeReport = (line) => {
    log.push(line);
    console.log('   [tcl]', line);
};

let failures = 0;
function check(name, ok, detail = '') {
    console.log(`${ok ? ' ok ' : 'FAIL'}  ${name}${detail ? ` -- ${detail}` : ''}`);
    if (!ok) failures++;
}

const Module = await createSpike();

// A plain call, for functions that cannot unwind.
const call = (fn, types = [], args = []) => Module.ccall(fn, 'number', types, args);

// An Asyncify call. Anything that can reach `emscripten_sleep` -- which means
// anything that turns the event loop -- unwinds the C stack and finishes on a
// later JS task, so the result is a promise. Calling one of these without
// awaiting it returns immediately with a meaningless value, which is exactly
// what the first version of this test did.
const callAsync = (fn, types = [], args = []) =>
    Module.ccall(fn, 'number', types, args, { async: true });

// 1. The interpreter comes up.
check('interpreter created', call('spike_init') === 0, log.at(-1));

// 2. Plain evaluation works, so the build is not merely linking.
call('spike_eval', ['string'], ['expr {6*7}']);
check('eval returns a result', log.at(-1) === 'ok 42', log.at(-1));

// 3. after + vwait, with a JS interval running underneath.
let ticks = 0;
const ticker = setInterval(() => ticks++, 10);

const wall = Date.now();
const rc = await callAsync('spike_after_vwait', ['number'], [300]);
const elapsed = Date.now() - wall;
clearInterval(ticker);

check('vwait returned', rc === 0, log.at(-1));
check('the timer actually waited', elapsed >= 250 && elapsed < 2000, `${elapsed}ms`);
// ~30 ticks are due in 300ms; anything in double figures means the JS event
// loop kept running. Zero would mean the thread was blocked.
check('JS kept running during vwait', ticks >= 10, `${ticks} timer ticks while Tcl waited`);

// 4. `vwait forever`, the shape the daemon's main ends in, left by a message from JS.
//
// The message goes on a queue rather than through a ccall. JS cannot call into
// the interpreter while it is suspended in Asyncify, so a direct call from
// this timer would never arrive -- which is how the first run of this test
// hung. The notifier's pump drains the queue on Tcl's own stack.
globalThis.spikeQueue = [];
let stopped = false;
setTimeout(() => {
    globalThis.spikeQueue.push('stop');
    stopped = true;
}, 200);

let foreverTicks = 0;
const ticker2 = setInterval(() => foreverTicks++, 10);
const foreverRc = await callAsync('spike_forever');
clearInterval(ticker2);

check('vwait forever returned', foreverRc === 0, log.at(-1));
check('it was JS that ended it', stopped && log.at(-1) === 'ok left vwait forever with stopped from JS');
check('JS kept running during vwait forever', foreverTicks >= 5, `${foreverTicks} ticks`);

console.log(failures ? `\n${failures} check(s) failed` : '\nall checks passed');
process.exit(failures ? 1 : 0);
