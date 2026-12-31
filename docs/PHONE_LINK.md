# Phone link

`GTPhoneLink` connects the Game Tools app on a Mac with its iPhone app. A phone pairs once with a QR code and connects again without one.
Both must be on the same network. There is no server, no account and no mode without encryption. The library knows nothing of `GTCore`: the Mac app
passes its project and jobs on through `PhoneLinkHostDelegate`.

## Use

The Mac:

```swift
let identity = try HostIdentity.loadOrCreate(folder: folder, store: store)     // the certificate, made on first use; off the main actor
let host = PhoneLinkHost(identity: identity, configuration: .init(mac: id, name: "Studio Mac"), store: store, delegate: app)
try await host.start()
let code = try await host.newPairingCode().encoded()                           // the content of the QR code
await host.send(.jobChanged(project: project, job: job))
try await host.remove(phone.id)
```

The phone:

```swift
let macs = PairedMacs(store: store)
let client = PhoneLinkClient(keys: try SecureEnclavePhoneKeys(store: store), macs: macs, name: deviceName)
let connection = try await client.pair(with: PairingCode(scanned: data))       // later: client.connect(to: macs.all()[0])
let request = try await connection.approvalRequest(forJob: 7, inProject: project)
try await connection.approve(request, reason: "Start the training on your Mac")
```

- The app chooses the `PhoneLinkStore`. `KeychainPhoneLinkStore` is for real use, `MemoryPhoneLinkStore` for tests and previews.
- `mac`, the id of the Mac, must stay the same for good, like the certificate. Pairing hangs on both.
- Requests on one connection run one after the other. A phone may have two connections, so a large file can use its own.
- Cancelling the task of a running request closes the connection, and so does a transfer that breaks off.
- Every error is a `PhoneLinkError` with a sentence for the person and a `kind` for the app. `notPaired` means: scan a new code.
- Both apps need `NSLocalNetworkUsageDescription` and `_gametools._tcp` in `NSBonjourServices`. The phone also needs `NSFaceIDUsageDescription` and
  `NSCameraUsageDescription`. A sandboxed Mac app needs the network server entitlement.

## Trust

| Question | Answer |
|---|---|
| Is this the right Mac? | The QR code holds the SHA-256 of the Mac's self-signed certificate. The phone accepts that certificate and no other, and checks it before it sends anything. Bonjour only finds addresses |
| May this phone pair? | It shows the one-time token of the QR code, and the person at the Mac says yes to its name |
| Is this the phone we know? | It signs a fresh challenge of the Mac with its connection key |
| Did a person approve this job? | The phone signs it with its approval key, which works only after Face ID, Touch ID or the passcode |

The phone makes both keys in the Secure Enclave, so they can't be copied. The Mac stores only public keys. A phone's id is the SHA-256 of its public
connection key, so no phone can take the place of another.

What this doesn't protect from: someone who controls the Mac's user account or the unlocked phone; someone who photographs the QR code and is quicker than
the owner, if the owner then says yes to a name they don't expect; and someone on the network who keeps the few places for new connections busy.
While it listens, the Mac shows its name and id to everyone on the network.

## Protocol 1

TLS 1.3 over TCP, without resumption. The service is `_gametools._tcp` with the TXT keys `version` and `mac`.

A frame is 4 bytes with the length of the content (unsigned, big-endian), 1 byte with its kind, then the content. Kind 1 is a JSON message, kind 2 a piece
of a file. The messages are the types in `Messages.swift`, in the JSON that Swift's `Codable` makes of them.

1. The Mac sends `hello` with its version, its id and a challenge of 32 random bytes.
2. The phone sends `connect` with its id and a signature, or `pair` with the token, its name, both public keys and a signature.
3. The Mac answers `welcome`, or `refused` with the reason, and then closes. It uses up a token before it asks anyone, whatever the answer will be.
4. The phone sends `ask` with a request, and the Mac sends `reply`. The Mac may send `event` between any two frames.

A picture or file comes as `stream` with its name and size, then the pieces, then `finished` with the SHA-256. `failed` can take the place of any of these.
A capture goes the other way: `capture` lists each file with its size and SHA-256, the Mac replies `ready`, the phone sends the pieces of all files in that
order, and the Mac replies `done`. No piece holds parts of two files.

Files collect in a hidden folder (`.incoming-…`) next to their destination. When all hashes match, one rename that never replaces anything puts them in place.
Otherwise the hidden folder is removed. Only a crash or a power cut can leave one behind.

### Signatures

ECDSA on P-256 with SHA-256, as 64 raw bytes. The signed bytes are a list of parts, each after its length (4 bytes, big-endian). The first part is a label:

| Label | Other parts |
|---|---|
| `gametools-phone-link/1/connect` | certificate hash, Mac id, challenge, phone id |
| `gametools-phone-link/1/pair` | certificate hash, Mac id, challenge, token, name, connection key, approval key |
| `gametools-phone-link/1/approve-job` | certificate hash, Mac id, phone id, project id, job number, digest of the description, nonce |

### Approving a job

1. The phone asks about a job. The Mac replies with the description, which includes the SHA-256 of the complete request, and a nonce of 32 random bytes.
2. The phone shows the description, works out its digest from what it shows, and signs after the person confirms.
3. The Mac burns the nonce, then checks the time, the signature against what it wrote down in step 1, and that the job still has the same description.
4. Only then does it call `approveJob`. The app compares the request's hash once more in the step that starts the job, because the job could change in between.

The nonce belongs to one phone and lasts two minutes. A wrong try uses it up. A Mac that restarts forgets all of them. Declining and cancelling need no
signature, because they start nothing.

### Limits

| What | Limit |
|---|---|
| Connections | 4 that haven't shown who they are, 8 of known phones, 2 for each phone (the oldest makes room) |
| Messages | 16 KiB before the phone is known, 1 MiB for a request, 8 MiB for an answer |
| Files | Pieces of 1 MiB; a picture 8 MiB; a file 1 GiB; a capture 256 files and 1 GiB in all |
| File names | Relative, 255 bytes, no part empty or starting with a dot, no backslash or control character, no name twice |
| Time | 15 s to connect, 15 s to say who it is, 2 minutes for the person at the Mac, 1 minute for an answer, 1 minute and 1 s for every 2 MiB for a file |
| Waiting | 16 approvals and 256 events for each phone |
