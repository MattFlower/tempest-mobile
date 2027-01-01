# Notifications: CloudKit or a push relay

2026-12-30, for session 11. Test code: `spikes/cloudkit/` on the
branch `cloudkit-spike`, which is not pushed.

## Recommendation

**CloudKit now; the relay later, if Live Activities, Android, different
events per device, or people without a shared Apple ID become worth hosting
for.** Nothing to host, no APNs key to guard, no extra process on the Mac.
Put delivery behind one small interface in the daemon, so a relay can be
added beside it.

What decided it:

1. The daemon itself can hold the entitlement, under launchd, notarised.
2. A locked phone got every push within 1.5 s on Wi-Fi. On cellular most took
   1 to 4 s, but one bad spell had delays of up to 3 minutes. **Its cause is
   unknown.** Later, side by side, a relay's kind of push did no better.
3. Apple sees no content, because we encrypt it first.

## Decided by the user, 2027-01-01

1. CloudKit first: one Apple ID for both devices, no Live Activities yet, and
   an unexplained slow spell on cellular accepted.
2. One choice of events for all of a person's devices, not one per phone.
3. The daemon's permanent App ID is `com.tempest.app.companion`, in lower case
   like the launchd label it already has.
4. Dev builds go without notifications.

PLAN.md's session 11 still describes the relay and a choice per phone, and
needs changing to match.

## Evidence

**M** = measured here (macOS 27.3, iPhone Duo), **D** = Apple's documentation,
**R** = another project's report.

### 1. Can the Mac side hold the entitlement? Yes

- **M** A bare binary cannot: claiming iCloud, it is killed at launch. **D**
  Apple's answer is to [wrap the daemon in an app-like
  structure](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement);
  CloudKit is [allowed with Developer
  ID](https://developer.apple.com/help/account/reference/supported-capabilities-macos/).
- **M** The daemon works *inside* that wrapper (`Contents/Helpers/….app`), so
  **no process is added**. launchd ran it with the app closed. Notarised
  without issues and accepted by Gatekeeper.
- **M** launchd pins the signing identifier, which the wrapper changes, so
  that update must register the daemon again.

### 2. Does a locked phone get it, in seconds, every time? Not every time

**M** From just before the Mac's write to the phone's extension starting:

| Phone locked | Arrived | Median | Slowest | Over 5 s |
|---|---|---|---|---|
| CloudKit, Wi-Fi, 18:47–21:37 | 28 of 28 | 0.8 s | 1.5 s | 0 |
| CloudKit, cellular, 19:41–20:34 | 9 of 13 | 21 s | 178 s | 5 |
| CloudKit, cellular, 21:45–22:15 | 7 of 7 | 2.0 s | 2.6 s | 0 |
| Straight to APNs, cellular, 21:39–22:18 | 9 of 9 | 1.4 s | 3.9 s | 0 |

- The last two rows alternated, priority 10 for APNs. CloudKit's extra 0.6 s
  is the write. **The bad spell was not caught side by side**, so CloudKit
  could still be worse in one. The signal there is weak; gaps between pushes
  were also longer then (3–8 minutes, against 2–3).
- The four missing were the first of a burst of five. **D** That fits APNs
  keeping [one waiting notification per
  app](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)
  for a phone it cannot reach, which a relay meets too. The app must read the
  real state from the daemon when it opens.
- The extension filled in the text on the locked phone every time. All of this
  went through Apple's development push servers. **R** In production: [5 of 5,
  median 0.52 s](https://github.com/sudoHG/AskKey/issues/281#issuecomment-6744230914),
  but about a minute lost after re-saving a subscription, so save it once.

### 3. What does Apple see?

- **M** `encryptedValues` cannot be used: a subscription may not put such a
  field in a push. So the daemon encrypts with the key agreed at pairing, in
  an ordinary field. 2,572 characters arrived; at 4,040 the field was dropped.
- Apple sees a time, a size, a random ID per agent and the fixed text that
  shows if the extension fails ("An agent needs you"). Nobody else sees any.

### 4. What can't it do?

| | CloudKit | Relay |
|---|---|---|
| Different Apple IDs, or a Mac without iCloud | **No** | Yes |
| Different events for each device, as PLAN.md has it | **M** Not simply: an iPad got pushes through the Duo's subscription | Yes |
| Live Activities (**D** [need an APNs server](https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications)) | **No** | Yes |
| Android | **No** | Through FCM |
| One notification per agent, updated | **M** Yes (`collapseIDKey`) | Yes |
| Withdrawing one | **M** 3 of 3 within 10 s, by silent push, which Apple [may throttle](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app) | The same |

### 5. What would shipping it cost?

- **Code:** Rust alone on the Mac (`objc2-cloud-kit`); on the phone, the
  extension and a subscription.
- **`bundle.sh`:** the nested `.app` with its own entitlements and profile,
  and the daemon's new path. **Dev builds have no notifications** unless
  signed with the Developer ID certificate.
- **Release:** notarisation is unchanged. The profile can be committed, but
  names the certificate that expires on 2027-12-29; renew both together. CI
  cannot test delivery, so check it by hand.
- **Environments:** Developer ID builds use production only. Fields there can
  never be removed. **M** A new shape of subscription must be made in
  development and deployed first. The permanent container,
  `iCloud.net.gotempest.Mobile`, exists, with the record type `Notice`
  (`sealed`, `thread`) in production.

## What we still don't know

What caused the bad spell, and whether a relay would share it; delivery through
the production push servers, and over weeks; how many silent withdrawals a day
Apple allows; CloudKit's write limits, which are unpublished
([errors say when to retry](https://developer.apple.com/documentation/technotes/tn3162-understanding-cloudkit-throttles)).

**So session 11 should record when the daemon sends each notification and when
it reaches the phone.** A late one can then be explained from ordinary use.
Nothing is lost meanwhile: the app reads its list from the Mac, not from pushes.

## If it is the relay (prices on 2026-12-30)

| | Cloudflare Worker | Fly.io |
|---|---|---|
| Cost | [Free to 100,000 requests a day](https://developers.cloudflare.com/workers/platform/pricing/), then $5 a month | [$2.19 a month](https://fly.io/pricing/), plus $0.15 per GB of disk; $5 of use a month free with a card |
| Built as | TypeScript or WebAssembly, with [Durable Objects](https://developers.cloudflare.com/durable-objects/platform/pricing/) (free too) | The planned Rust binary, with SQLite |

**I would pick Cloudflare**: you only deploy; Fly.io also needs a machine and
disk looked after. You hold the APNs key,
[limited to this app and to
production](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns),
as the host's secret
([Cloudflare](https://developers.cloudflare.com/workers/configuration/secrets/),
[Fly](https://fly.io/docs/apps/secrets/)). Anyone who can deploy can use it.
