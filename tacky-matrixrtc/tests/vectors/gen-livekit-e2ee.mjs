// gen-livekit-e2ee.mjs -- known-answer vectors for tacky-matrixrtc's frame
// cryptor, made by LiveKit's own E2EE worker (the npm package livekit-client,
// dist/livekit-client.e2ee.worker.mjs: the FrameCryptor and
// ParticipantKeyHandler of client-sdk-js src/e2ee/worker/) under Node.
//
//   npm install livekit-client@2.23.0
//   node gen-livekit-e2ee.mjs > livekit-e2ee.json
//
// Nothing here re-implements the format: frames go through the worker's
// `encode` and `decode` transforms exactly as a browser's encoded streams
// would hand them over. Two things are pinned so the output is
// deterministic: Math.random (the worker starts each SSRC's send counter at
// floor(Math.random() * 0xffff); here at floor(R * 0xffff) for the R each
// vector names) and the key material (fixed bytes, imported as HKDF
// material, as Element Call's MatrixKeyProvider does with the 32 bytes of an
// io.element.call.encryption_keys message).
import { webcrypto } from 'node:crypto';
import { ReadableStream, WritableStream, TransformStream } from 'node:stream/web';

if (!globalThis.crypto) globalThis.crypto = webcrypto;
globalThis.ReadableStream ??= ReadableStream;
globalThis.WritableStream ??= WritableStream;
globalThis.TransformStream ??= TransformStream;
globalThis.self = globalThis;
globalThis.onmessage = null;
const posted = [];
globalThis.postMessage = (m) => posted.push(m);
class RTCEncodedAudioFrame {}
class RTCEncodedVideoFrame {}
globalThis.RTCEncodedAudioFrame = RTCEncodedAudioFrame;
globalThis.RTCEncodedVideoFrame = RTCEncodedVideoFrame;

let random = 0;
Math.random = () => random;

await import('./node_modules/livekit-client/dist/livekit-client.e2ee.worker.mjs');
const worker = globalThis.onmessage;
const send = (kind, data) => worker({ data: { kind, data } });
const settle = () => new Promise((r) => setTimeout(r, 30));

const hex = (b) => Buffer.from(b instanceof ArrayBuffer ? new Uint8Array(b) : b).toString('hex');
const unhex = (h) => new Uint8Array(Buffer.from(h, 'hex'));

const KEY_A = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const KEY_B = 'f0e1d2c3b4a5968778695a4b3c2d1e0f00112233445566778899aabbccddeeff';

const material = (h) =>
  crypto.subtle.importKey('raw', unhex(h), 'HKDF', false, ['deriveBits', 'deriveKey']);

// The options Element Call hands the worker (MSC4195's text: keySize 128,
// keyringSize 256; the ratchet window and tolerance are the js defaults).
send('init', {
  loglevel: 'silent',
  keyProviderOptions: {
    sharedKey: false,
    ratchetSalt: 'LKFrameEncryptionKey',
    ratchetWindowSize: 8,
    failureTolerance: 10,
    keyringSize: 256,
    keySize: 128,
  },
});
await settle();

function frameOf(v) {
  const meta = { synchronizationSource: v.ssrc, payloadType: 96 };
  if (v.kind === 'audio') {
    meta.mimeType = 'audio/opus';
    return { data: unhex(v.plain).buffer, timestamp: v.rtp_timestamp, getMetadata: () => meta };
  }
  meta.mimeType = `video/${v.codec.toUpperCase()}`;
  return {
    data: unhex(v.plain).buffer,
    timestamp: v.rtp_timestamp,
    type: v.keyframe ? 'key' : 'delta',
    getMetadata: () => meta,
  };
}

let trackSeq = 0;
async function transform(kind, participant, codec, frame) {
  const trackId = `track-${trackSeq++}`;
  let src;
  const readable = new ReadableStream({ start: (c) => (src = c) });
  const out = [];
  const writable = new WritableStream({ write: (f) => out.push(f) });
  send(kind, {
    participantIdentity: participant,
    trackId,
    readableStream: readable,
    writableStream: writable,
    codec: codec === 'opus' ? undefined : codec,
    hasPacketTrailer: false,
  });
  await settle();
  src.enqueue(frame);
  await settle();
  src.close();
  await settle();
  return out;
}

const vectors = [];
async function vector(v) {
  random = v.random;
  const participant = `p-${vectors.length}`;
  send('enable', { enabled: true, participantIdentity: participant });
  send('setKey', {
    participantIdentity: participant,
    key: await material(v.key),
    keyIndex: v.key_index,
    updateCurrentKeyIndex: true,
  });
  for (let i = 0; i < (v.ratchets ?? 0); i++) {
    send('ratchetRequest', { participantIdentity: participant, keyIndex: v.key_index });
    await settle();
  }
  await settle();
  const enc = await transform('encode', participant, v.codec, frameOf(v));
  if (enc.length !== 1) throw new Error(`${v.name}: ${enc.length} frames out`);
  const encrypted = hex(enc[0].data);

  // Back through the worker's decoder under the key as sent (not ratcheted):
  // a ratcheted sender is recovered by the receiver's ratchet window.
  const receiver = `${participant}-rx`;
  send('enable', { enabled: true, participantIdentity: receiver });
  send('setKey', {
    participantIdentity: receiver,
    key: await material(v.key),
    keyIndex: v.key_index,
    updateCurrentKeyIndex: true,
  });
  await settle();
  const dec = await transform('decode', receiver, v.codec, frameOf({ ...v, plain: encrypted }));
  const decrypted = dec.length === 1 ? hex(dec[0].data) : null;

  vectors.push({
    name: v.name,
    kind: v.kind,
    codec: v.codec,
    keyframe: !!v.keyframe,
    key: v.key,
    key_index: v.key_index,
    ratchets: v.ratchets ?? 0,
    ssrc: v.ssrc,
    rtp_timestamp: v.rtp_timestamp,
    send_count: Math.floor(v.random * 0xffff),
    plain: v.plain,
    encrypted,
    decrypted,
  });
}

const vp8key = '500200' + '9d012a' + '10001000' + '00112233445566778899aabbccddeeff'.repeat(3);
await vector({ name: 'opus', kind: 'audio', codec: 'opus', key: KEY_A, key_index: 0, random: 0,
  ssrc: 0x11223344, rtp_timestamp: 48000, plain: 'fc' + 'a1b2c3d4e5f60718293a4b5c6d7e8f90'.repeat(4) });
await vector({ name: 'opus-index-5', kind: 'audio', codec: 'opus', key: KEY_B, key_index: 5, random: 0.5,
  ssrc: 0xdeadbeef, rtp_timestamp: 960, plain: '78' + '00ff'.repeat(30) });
await vector({ name: 'opus-ts-wrap', kind: 'audio', codec: 'opus', key: KEY_A, key_index: 255, random: 0.999,
  ssrc: 1, rtp_timestamp: 5, plain: '08' + '42'.repeat(9) });
await vector({ name: 'vp8-key', kind: 'video', codec: 'vp8', keyframe: true, key: KEY_A, key_index: 1, random: 0,
  ssrc: 0x01020304, rtp_timestamp: 90000, plain: vp8key });
await vector({ name: 'vp8-delta', kind: 'video', codec: 'vp8', keyframe: false, key: KEY_A, key_index: 1, random: 0.25,
  ssrc: 0x01020304, rtp_timestamp: 93000, plain: '310200' + '0123456789abcdef'.repeat(8) });
await vector({ name: 'vp9', kind: 'video', codec: 'vp9', keyframe: true, key: KEY_B, key_index: 0, random: 0,
  ssrc: 77, rtp_timestamp: 180000, plain: '8249834200' + 'cafebabe'.repeat(10) });
await vector({ name: 'h264-key', kind: 'video', codec: 'h264', keyframe: true, key: KEY_A, key_index: 2, random: 0,
  ssrc: 0x55667788, rtp_timestamp: 270000,
  plain: '00000001' + '6764001facd9' + '00000001' + '68ee3cb0' + '00000001' + '6588842143556677' + '000000000300ff'.repeat(4) });
await vector({ name: 'h264-delta-3byte', kind: 'video', codec: 'h264', keyframe: false, key: KEY_A, key_index: 2, random: 0,
  ssrc: 0x55667788, rtp_timestamp: 273000, plain: '000001' + '419a21435566' + '0000030001'.repeat(5) });
await vector({ name: 'vp8-ratcheted-1', kind: 'video', codec: 'vp8', keyframe: false, key: KEY_A, key_index: 3, ratchets: 1,
  random: 0, ssrc: 9, rtp_timestamp: 6000, plain: '510100' + 'cd'.repeat(40) });
// The worker's own decoder does not recover this one (decrypted: null): its
// ratchet window re-derives one step from the stored key on every attempt.
await vector({ name: 'vp8-ratcheted-3', kind: 'video', codec: 'vp8', keyframe: false, key: KEY_B, key_index: 7, ratchets: 3,
  random: 0, ssrc: 9, rtp_timestamp: 3000, plain: '510100' + 'ab'.repeat(40) });

// The SIF trailer: a frame ending in the trailer the SFU named passes the
// decoder untouched only when its body is one of the known SIF payloads
// (sifPayload.ts); the Opus silence frame here.
const sif = 'c0ffee5af00d';
send('setSifTrailer', { trailer: unhex(sif) });
const silence = 'f8fffe' + '00'.repeat(77);
const sp = 'sif-rx';
send('enable', { enabled: true, participantIdentity: sp });
send('setKey', { participantIdentity: sp, key: await material(KEY_A), keyIndex: 0, updateCurrentKeyIndex: true });
await settle();
const sifOut = await transform('decode', sp, 'opus',
  frameOf({ kind: 'audio', ssrc: 3, rtp_timestamp: 0, plain: silence + sif }));
const sifOther = await transform('decode', sp, 'opus',
  frameOf({ kind: 'audio', ssrc: 3, rtp_timestamp: 0, plain: 'f8fffe' + '01'.repeat(77) + sif }));

const pkg = JSON.parse(
  (await import('node:fs')).readFileSync(new URL('./node_modules/livekit-client/package.json', import.meta.url)),
);
console.log(JSON.stringify({
  source: `livekit-client ${pkg.version} (npm), dist/livekit-client.e2ee.worker.mjs, run by gen-livekit-e2ee.mjs`,
  options: { keySize: 128, keyringSize: 256, ratchetWindowSize: 8, failureTolerance: 10, ratchetSalt: 'LKFrameEncryptionKey' },
  frames: vectors,
  sif: {
    trailer: sif,
    silence_in: silence + sif,
    silence_out: sifOut.length === 1 ? hex(sifOut[0].data) : null,
    other_in: 'f8fffe' + '01'.repeat(77) + sif,
    other_passed: sifOther.length,
  },
}, null, 1));
process.exit(0);
