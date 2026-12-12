# Movie Buff — Communities (Phase 1) Technical Spec

> Status: planning → implementation. Branch work off `main`. **Do not push until the user asks.**
> Decisions (2026-12-09): WebSocket chat · free-with-limits · text-only chat · Community is a
> **new tab** and **Profile moves to a permanent top-right icon** · user-created communities are
> **Phase 1b** · report review = stored + **emailed** via `EmailService` (24h manual review).

## 1. Scope
**Phase 1 (this build):** browse/join **official (seeded)** communities; community home with
**live text chat (WebSocket)**, an async **discussion feed**, and **community watch parties**
(reusing the existing `WatchParty` engine); full **moderation/compliance** layer.
**Phase 1b (next increment):** user-created communities with propose→vote→live threshold.
**Out (later phases):** Movie Roulette / stranger matchmaking.

## 2. Navigation
- Tab bar becomes: **Browse · Reels · Find · Party · Community** (Community is the new 5th tab).
- **Profile leaves the tab bar** and becomes a permanent **top-right** toolbar icon across the main
  screens (mirrors the Messages icon on the top-left). Friends + settings stay inside Profile;
  Messages stays top-left.
- Community tab sections: **Discover** (browse/join) · **Your Communities** · *(later: Roulette)*.
  A community's home uses the Threads-style underline tabs: **Chat | Posts | Parties | About**.

## 3. Data model (Fluent; new migrations registered in `configure.swift`)
- **Community** — `name`, `slug` (unique), `description`, `category`, `coverColorHex`,
  `coverImageData?`, `isOfficial: Bool`, `createdBy: User?`, `status` (`proposed`/`live`/`archived`),
  `guidelines`, `memberCount` (denormalized), `requiredToGoLive: Int`, timestamps.
- **CommunityMembership** — `community`, `user`, `role` (`owner`/`moderator`/`member`),
  `status` (`active`/`banned`), `acceptedGuidelinesAt: Date?`; unique(community,user).
- **CommunityPost** — `community`, `author`, `content`, `isPinned`, `likeCount`, `isRemoved`, ts.
- **CommunityMessage** — `community`, `author`, `content` (text only), `createdAt` (chat history).
- **CommunityProposalVote** (1b) — `community`, `user`, ts; unique(community,user).
- **CommunityReport** — `community`, `reporter`, `targetType` (post/message/user), `targetID`,
  `reason`, `status`, ts.
- **Reuse:** `UserBlock` (global block), `UserReport`, `SafetyController.isBlockedBetween`,
  `PushService`, `RateLimitMiddleware`, `EmailService`.

## 4. REST API (`CommunityController`)
```
GET    /communities                      list live (filters: category, q, joined)
GET    /communities/:id                  detail + your membership/role
POST   /communities                      create (proposed)        [limit-gated]  (1b)
POST   /communities/:id/join             join (live) / vote (proposed)
POST   /communities/:id/leave
POST   /communities/:id/accept-guidelines
GET    /communities/:id/posts            paginated feed
POST   /communities/:id/posts            create post              [moderated]
DELETE /communities/:id/posts/:pid       remove (author or mod)
POST   /communities/:id/posts/:pid/like
GET    /communities/:id/messages         chat history (before=cursor)
POST   /communities/:id/report
POST   /communities/:id/members/:uid/ban (mod/owner)
POST   /communities/:id/watch-parties    start a community party (reuses WatchParty + communityID)
```
Authenticated-but-free; **limits** enforced inline (not via `PremiumMiddleware`).

## 5. WebSocket chat
- Route `GET /communities/:id/ws` (upgrade). **Auth on upgrade**: read bearer token from query/first
  frame → resolve `UserToken` → verify active membership + not banned + guidelines accepted.
- **`actor CommunityChatHub`**: `communityID → Set<WebSocket>`; add on connect, remove on close.
- Inbound message → rate-limit → moderation (§7) → persist `CommunityMessage` → broadcast
  (skip blocked pairs).
- JSON protocol: client `{type:"message",content}`; server `{type:"message",id,author,content,createdAt}`,
  `{type:"presence",count}`, `{type:"removed",id}`, `{type:"error",reason}`.
- History via `GET /messages` on open, then live.
- **Scaling caveat:** in-memory hub is fine on a single Render instance (current setup). Multi-instance
  autoscale would require Redis pub/sub. Note in code.
- **Client:** `URLSessionWebSocketTask`-backed `@Observable CommunityChatSocket` with receive loop +
  backoff reconnect + disconnect-on-background.

## 6. Free-with-limits (tunable)
| Limit | Free | Premium |
|---|---|---|
| Communities joined | 5 | unlimited |
| Communities created (1b) | 1 (propose→vote only) | up to 3 |
| Chat messages | ~10/min | ~30/min |

## 7. Moderation & App Store compliance (Guideline 1.2 — ship WITH the core)
- **Guidelines acceptance** gate on first join (`acceptedGuidelinesAt`); global EULA + per-community
  rules (extend `LegalController`).
- **Report** message/post/user → `CommunityReport` stored **and emailed to admin** via `EmailService`
  (24h manual review at launch).
- **Block** — reuse `UserBlock`; filter blocked users client+server.
- **Content filtering** — on-device **FoundationModels** toxicity/sexual/harassment classifier on the
  client before send + server deny-list backstop.
- **Mod tools** — owner/moderator remove posts/messages, ban members.
- **Age rating** — chat-with-strangers likely pushes App Store rating to **17+**.

## 8. Client screens (SwiftUI, flat/social design)
`CommunityTabView` (Discover · Your Communities) · `CommunityDiscoverView` · `CommunityDetailView`
(header + Chat|Posts|Parties|About) · report/block/guidelines sheets · Profile moved to top-right icon.

## 9. Build order (milestones)
1. Models + migrations + **seed official communities**; list/detail/join/leave (REST) + Discover/Detail UI;
   nav change (Community tab + Profile → top-right). *(No chat yet.)*
2. Guidelines acceptance + report/block + email digest.
3. Posts feed (async).
4. WebSocket chat (hub + auth + persistence + history) + client socket.
5. On-device moderation + server deny-list + mod remove/ban.
6. Community watch parties (reuse engine).
7. (1b) user-created + propose/vote threshold.
8. Free-limit enforcement + polish.

## 10. Risks
- WS on Render OK; single-instance in-memory hub now, Redis only if autoscaled.
- Chat retention/pagination from day one.
- 17+ age rating + documented report→remove workflow are required for approval.
- Multi-PR feature: TestFlight milestones 1–2 before chat.
