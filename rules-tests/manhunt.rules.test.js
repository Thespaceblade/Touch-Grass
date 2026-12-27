/**
 * Firestore security rules tests for Manhunt catch + presence paths.
 *
 * Run from repo root:
 *   cd rules-tests && npm install && npm test
 */

const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");
const { before, after, describe, it } = require("node:test");
const assert = require("node:assert/strict");

const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require("@firebase/rules-unit-testing");

const RULES_PATH = resolve(__dirname, "../firestore.rules");
const PROJECT_ID = "touch-grass-rules-test";

let testEnv;

function sessionBase(overrides = {}) {
  return {
    id: "session-1",
    hostId: "host-auth",
    hostAuthUid: "host-auth",
    hostPlayerId: "host-player",
    gameState: "active",
    gameType: "manhunt",
    joinCode: "123456",
    catchDistance: 10,
    hunterCount: 1,
    gameNumber: 1,
    players: [],
    playerIds: [],
    memberAuthUids: [],
    playerAuthByPlayerId: {},
    ...overrides,
  };
}

function player(id, authUserId, role, isAlive = true) {
  return {
    id,
    authUserId,
    displayName: id,
    latitude: 37.77,
    longitude: -122.42,
    role,
    isAlive,
    lastUpdated: Date.now() / 1000,
  };
}

function roster(players) {
  const playerIds = players.map((p) => p.id);
  const memberAuthUids = [...new Set(players.map((p) => p.authUserId))];
  const playerAuthByPlayerId = Object.fromEntries(
    players.map((p) => [p.id, p.authUserId])
  );
  return { players, playerIds, memberAuthUids, playerAuthByPlayerId };
}

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: {
      rules: readFileSync(RULES_PATH, "utf8"),
      host: "127.0.0.1",
      port: 8080,
    },
  });
});

after(async () => {
  await testEnv?.cleanup();
});

describe("Manhunt member catch updates", () => {
  const hostPlayer = player("host-player", "host-auth", "hider");
  const hunterPlayer = player("hunter-player", "hunter-auth", "hunter");
  const hiderTarget = player("hider-target", "hider-auth", "hider");
  const players = [hostPlayer, hunterPlayer, hiderTarget];
  const rosterFields = roster(players);

  before(async () => {
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc("sessions/session-1").set(
        sessionBase({
          ...rosterFields,
          firstTaggedPlayerId: null,
        })
      );
    });
  });

  it("allows non-host hunter first catch when host is a hider", async () => {
    const db = testEnv.authenticatedContext("hunter-auth").firestore();
    const deadHider = { ...hiderTarget, isAlive: false };
    const ref = db.doc("sessions/session-1");

    await assertSucceeds(
      ref.update({
        players: [hostPlayer, hunterPlayer, deadHider],
        firstTaggedPlayerId: "hider-target",
      })
    );

    const snap = await ref.get();
    assert.equal(snap.data().firstTaggedPlayerId, "hider-target");
    assert.equal(
      snap.data().players.find((p) => p.id === "hider-target").isAlive,
      false
    );
  });

  it("allows second catch by another hunter", async () => {
    const secondHider = player("hider-two", "hider-two-auth", "hider");
    await testEnv.withSecurityRulesDisabled(async (context) => {
      const snap = await context.firestore().doc("sessions/session-1").get();
      const data = snap.data();
      data.players.push(secondHider);
      data.playerIds.push(secondHider.id);
      data.memberAuthUids.push(secondHider.authUserId);
      data.playerAuthByPlayerId[secondHider.id] = secondHider.authUserId;
      await context.firestore().doc("sessions/session-1").set(data);
    });

    const db = testEnv.authenticatedContext("hunter-auth").firestore();
    const dead = { ...secondHider, isAlive: false };
    const snap = await db.doc("sessions/session-1").get();
    const data = snap.data();
    const updatedPlayers = data.players.map((p) =>
      p.id === secondHider.id ? dead : p
    );

    await assertSucceeds(
      db.doc("sessions/session-1").update({
        players: updatedPlayers,
        firstTaggedPlayerId: data.firstTaggedPlayerId,
      })
    );
  });

  it("allows hider honor first tag (self only)", async () => {
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc("sessions/session-1").set(
        sessionBase({
          ...roster([
            hostPlayer,
            hunterPlayer,
            player("solo-hider", "solo-hider-auth", "hider"),
          ]),
          firstTaggedPlayerId: null,
        })
      );
    });

    const solo = player("solo-hider", "solo-hider-auth", "hider");
    const db = testEnv.authenticatedContext("solo-hider-auth").firestore();
    const dead = { ...solo, isAlive: false };

    await assertSucceeds(
      db.doc("sessions/session-1").update({
        players: [hostPlayer, hunterPlayer, dead],
        firstTaggedPlayerId: "solo-hider",
      })
    );
  });

  it("denies hider marking another hider dead", async () => {
    const db = testEnv.authenticatedContext("solo-hider-auth").firestore();
    const snap = await db.doc("sessions/session-1").get();
    const data = snap.data();
    const victim = data.players.find((p) => p.id === "hider-target") || hiderTarget;
    const deadOther = { ...victim, isAlive: false };

    await assertFails(
      db.doc("sessions/session-1").update({
        players: data.players.map((p) =>
          p.id === victim.id ? deadOther : p
        ),
        firstTaggedPlayerId: victim.id,
      })
    );
  });

  it("denies non-member catch write", async () => {
    const db = testEnv.authenticatedContext("outsider-auth").firestore();
    const deadHider = { ...hiderTarget, isAlive: false };

    await assertFails(
      db.doc("sessions/session-1").update({
        players: [hostPlayer, hunterPlayer, deadHider],
        firstTaggedPlayerId: "hider-target",
      })
    );
  });
});

describe("Member presence updates", () => {
  it("allows member to update players heartbeat fields", async () => {
    const p = player("p1", "member-auth", "hider");
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc("sessions/presence-1").set(
        sessionBase({
          gameState: "active",
          ...roster([p]),
        })
      );
    });

    const db = testEnv.authenticatedContext("member-auth").firestore();
    const bumped = {
      ...p,
      lastUpdated: Date.now() / 1000 + 60,
    };

    await assertSucceeds(
      db.doc("sessions/presence-1").update({
        players: [bumped],
        playerIds: ["p1"],
        memberAuthUids: ["member-auth"],
        playerAuthByPlayerId: { p1: "member-auth" },
      })
    );
  });
});

describe("Host game-state transitions", () => {
  const hostPlayer = player("host-player", "host-auth", "hider");
  const guestPlayer = player("guest-player", "guest-auth", "hider");
  const rosterFields = roster([hostPlayer, guestPlayer]);

  async function seedSession(id, gameState, overrides = {}) {
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc(`sessions/${id}`).set(
        sessionBase({
          id,
          gameState,
          ...rosterFields,
          ...overrides,
        })
      );
    });
  }

  it("allows host to begin a lobby game without changing the roster", async () => {
    await seedSession("start-1", "lobby");
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertSucceeds(
      db.doc("sessions/start-1").update({
        gameState: "active",
        players: [
          { ...hostPlayer, role: "hunter" },
          { ...guestPlayer, role: "hider" },
        ],
        playerIds: ["host-player", "guest-player"],
        memberAuthUids: ["host-auth", "guest-auth"],
        playerAuthByPlayerId: {
          "host-player": "host-auth",
          "guest-player": "guest-auth",
        },
      })
    );
  });

  it("allows host to close a lobby by leaving", async () => {
    await seedSession("start-6", "lobby");
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertSucceeds(
      db.doc("sessions/start-6").update({
        gameState: "ended",
        endReason: "hostLeft",
      })
    );
  });

  it("denies ending a lobby for any reason other than the host leaving", async () => {
    await seedSession("start-7", "lobby");
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertFails(db.doc("sessions/start-7").update({ gameState: "ended" }));
  });

  it("denies a guest closing the lobby", async () => {
    await seedSession("start-8", "lobby");
    const db = testEnv.authenticatedContext("guest-auth").firestore();

    await assertFails(
      db.doc("sessions/start-8").update({
        gameState: "ended",
        endReason: "hostLeft",
      })
    );
  });

  it("denies stale host lobby writes after the game is active", async () => {
    await seedSession("start-2", "active");
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertFails(
      db.doc("sessions/start-2").update({
        gameState: "lobby",
        players: [hostPlayer, guestPlayer],
        playerIds: ["host-player", "guest-player"],
        memberAuthUids: ["host-auth", "guest-auth"],
        playerAuthByPlayerId: {
          "host-player": "host-auth",
          "guest-player": "guest-auth",
        },
      })
    );
  });

  it("denies stale host lobby writes during CTF flag placement", async () => {
    await seedSession("start-3", "flagPlacement", {
      gameType: "captureTheFlag",
    });
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertFails(
      db.doc("sessions/start-3").update({
        gameState: "lobby",
        players: [hostPlayer, guestPlayer],
        playerIds: ["host-player", "guest-player"],
        memberAuthUids: ["host-auth", "guest-auth"],
        playerAuthByPlayerId: {
          "host-player": "host-auth",
          "guest-player": "guest-auth",
        },
      })
    );
  });

  it("allows flag placement to move forward to active", async () => {
    await seedSession("start-4", "flagPlacement", {
      gameType: "captureTheFlag",
    });
    const db = testEnv.authenticatedContext("host-auth").firestore();

    await assertSucceeds(
      db.doc("sessions/start-4").update({
        gameState: "active",
      })
    );
  });

  it("allows host to end an active game and then return to lobby", async () => {
    await seedSession("start-5", "active");
    const db = testEnv.authenticatedContext("host-auth").firestore();
    const ref = db.doc("sessions/start-5");

    await assertSucceeds(ref.update({ gameState: "ended" }));
    await assertSucceeds(
      ref.update({
        gameState: "lobby",
        gameNumber: 2,
        players: [hostPlayer, guestPlayer],
        playerIds: ["host-player", "guest-player"],
        memberAuthUids: ["host-auth", "guest-auth"],
        playerAuthByPlayerId: {
          "host-player": "host-auth",
          "guest-player": "guest-auth",
        },
      })
    );
  });
});

describe("Host handover", () => {
  const now = () => Date.now() / 1000;

  async function seed(id, { hostSeen, hostIndex = 0, gameState = "active" }) {
    const host = { ...player("host-player", "host-auth", "hider"), lastUpdated: now() - hostSeen };
    const guest = player("guest-player", "guest-auth", "hunter");
    const other = player("other-player", "other-auth", "hider");
    const players = [guest, other];
    players.splice(hostIndex, 0, host);
    await testEnv.withSecurityRulesDisabled(async (context) => {
      const db = context.firestore();
      await db.doc(`sessions/${id}`).set(sessionBase({ id, gameState, ...roster(players) }));
      await db.doc("joinCodes/123456").set({
        hostId: "host-auth",
        joinCode: "123456",
        sessionId: id,
        gameType: "manhunt",
      });
    });
  }

  function claim(id, { auth = "guest-auth", playerId = "guest-player", uid = auth, fromIndex = 0, extra = {} } = {}) {
    return testEnv.authenticatedContext(auth).firestore().doc(`sessions/${id}`).update({
      hostPlayerId: playerId,
      hostAuthUid: uid,
      hostId: uid,
      hostHandover: { fromIndex },
      ...extra,
    });
  }

  it("lets a member take over from a silent host and end the game", async () => {
    await seed("handover-1", { hostSeen: 130 });
    await assertSucceeds(claim("handover-1"));

    const db = testEnv.authenticatedContext("guest-auth").firestore();
    await assertSucceeds(db.doc("sessions/handover-1").update({ gameState: "ended", endReason: "completed" }));

    const batch = db.batch();
    batch.delete(db.doc("sessions/handover-1"));
    batch.delete(db.doc("joinCodes/123456"));
    await assertSucceeds(batch.commit());
  });

  it("stops the old host writing after a handover", async () => {
    await seed("handover-2", { hostSeen: 130 });
    await assertSucceeds(claim("handover-2"));
    const db = testEnv.authenticatedContext("host-auth").firestore();
    await assertFails(db.doc("sessions/handover-2").update({ gameState: "ended" }));
  });

  it("allows only one of two claims", async () => {
    await seed("handover-3", { hostSeen: 130 });
    await assertSucceeds(claim("handover-3"));
    await assertFails(claim("handover-3", { auth: "other-auth", playerId: "other-player" }));
  });

  it("works when the host is not first in the roster", async () => {
    await seed("handover-4", { hostSeen: 130, hostIndex: 2 });
    await assertSucceeds(claim("handover-4", { fromIndex: 2 }));
  });

  it("denies a takeover while the host is connected", async () => {
    await seed("handover-5", { hostSeen: 20 });
    await assertFails(claim("handover-5"));
  });

  it("denies pointing at another player's stale row", async () => {
    await seed("handover-6", { hostSeen: 20 });
    await assertFails(claim("handover-6", { fromIndex: 1 }));
  });

  it("denies claiming the seat for someone else", async () => {
    await seed("handover-7", { hostSeen: 130 });
    await assertFails(claim("handover-7", { playerId: "other-player" }));
    await assertFails(claim("handover-7", { playerId: "other-player", uid: "other-auth" }));
  });

  it("denies outsiders", async () => {
    await seed("handover-8", { hostSeen: 130 });
    await assertFails(claim("handover-8", { auth: "stranger" }));
  });

  it("denies changing anything else in the same write", async () => {
    await seed("handover-9", { hostSeen: 130 });
    await assertFails(claim("handover-9", { extra: { gameState: "ended" } }));
  });

  it("denies a takeover in the lobby", async () => {
    await seed("handover-10", { hostSeen: 130, gameState: "lobby" });
    await assertFails(claim("handover-10"));
  });
});

describe("Zombie Tag member updates", () => {
  const zombie = player("zombie-player", "zombie-auth", "zombie");
  const human = player("human-player", "human-auth", "human");
  const host = player("host-player", "host-auth", "human");

  async function seed(id) {
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc(`sessions/${id}`).set(sessionBase({
        id,
        gameType: "zombieTag",
        bubble: { startRadius: 300 },
        ...roster([host, zombie, human]),
      }));
    });
  }

  function update(id, auth, data) {
    return testEnv.authenticatedContext(auth).firestore().doc(`sessions/${id}`).update(data);
  }

  it("lets a non-host zombie infect a human", async () => {
    await seed("zombie-1");
    await assertSucceeds(update("zombie-1", "zombie-auth", {
      players: [host, zombie, { ...human, role: "zombie" }],
      firstTaggedPlayerId: "human-player",
    }));
  });

  it("lets a later infection keep the first tagged player", async () => {
    await seed("zombie-2");
    await assertSucceeds(update("zombie-2", "zombie-auth", {
      players: [host, zombie, { ...human, role: "zombie" }],
      firstTaggedPlayerId: "human-player",
    }));
    await assertSucceeds(update("zombie-2", "human-auth", {
      players: [{ ...host, role: "zombie" }, zombie, { ...human, role: "zombie" }],
      firstTaggedPlayerId: "human-player",
    }));
  });

  it("lets a human report leaving the zone", async () => {
    await seed("zombie-3");
    await assertSucceeds(update("zombie-3", "human-auth", {
      players: [host, zombie, { ...human, isAlive: false }],
    }));
  });

  it("denies a member changing the zone along with a tag", async () => {
    await seed("zombie-4");
    await assertFails(update("zombie-4", "zombie-auth", {
      players: [host, zombie, { ...human, role: "zombie" }],
      bubble: { startRadius: 100 },
    }));
  });

  it("denies outsiders", async () => {
    await seed("zombie-5");
    await assertFails(update("zombie-5", "stranger", {
      players: [host, zombie, { ...human, role: "zombie" }],
    }));
  });
});

describe("Capture The Flag member updates", () => {
  const flagA = { ...player("flag-a", "flag-a-auth", "teamA"), isFlag: true };
  const flagB = { ...player("flag-b", "flag-b-auth", "teamB"), isFlag: true };
  const players = [
    player("host-player", "host-auth", "teamA"),
    flagA,
    flagB,
    player("runner-b", "runner-b-auth", "teamB"),
  ];
  const zone = { centerLatitude: 37.77, centerLongitude: -122.42, radius: 15, confirmedAt: 1 };
  const ref = (uid) =>
    testEnv.authenticatedContext(uid).firestore().doc("sessions/session-ctf");
  const move = (playerIndex, fields) => ({ ctfMove: { playerIndex }, ...fields });
  const moveFlag = (playerIndex, flagId, flagCarriers) => ({
    ctfMove: { playerIndex, flagId },
    flagCarriers,
  });

  async function seed(overrides = {}) {
    await testEnv.withSecurityRulesDisabled(async (context) => {
      await context.firestore().doc("sessions/session-ctf").set(
        sessionBase({
          ...roster(players),
          id: "session-ctf",
          gameType: "Capture The Flag",
          gameState: "flagPlacement",
          bubble: { startRadius: 300, startTime: 1 },
          teamAFlagPlaced: false,
          teamBFlagPlaced: false,
          teamASafeZone: null,
          teamBSafeZone: null,
          flagCarriers: {},
          ...overrides,
        })
      );
    });
  }
  const ready = {
    teamAFlagPlaced: true,
    teamBFlagPlaced: true,
    teamASafeZone: zone,
    teamBSafeZone: zone,
  };

  it("runs a full round without the host's phone", async () => {
    await seed();
    await assertSucceeds(ref("flag-a-auth").update(move(1, { players, teamAFlagPlaced: true })));
    await assertSucceeds(ref("flag-b-auth").update(move(2, { players, teamBFlagPlaced: true })));
    await assertSucceeds(ref("flag-a-auth").update(move(1, { teamASafeZone: zone })));
    await assertSucceeds(ref("runner-b-auth").update(move(3, { teamBSafeZone: zone })));
    await assertSucceeds(
      ref("runner-b-auth").update(move(3, { gameState: "active", "bubble.startTime": 99 }))
    );
    await assertSucceeds(
      ref("runner-b-auth").update(moveFlag(3, "flag-a", { "flag-a": "runner-b" }))
    );
    await assertSucceeds(ref("flag-a-auth").update(moveFlag(1, "flag-a", {})));
  });

  it("lets a carrier undo a capture while the other flag is out", async () => {
    await seed({
      ...ready,
      gameState: "active",
      flagCarriers: { "flag-a": "runner-b", "flag-b": "host-player" },
    });
    await assertSucceeds(
      ref("runner-b-auth").update(moveFlag(3, "flag-a", { "flag-b": "host-player" }))
    );
  });

  it("lets a flag report being captured", async () => {
    await seed({ ...ready, gameState: "active" });
    await assertSucceeds(
      ref("flag-a-auth").update(moveFlag(1, "flag-a", { "flag-a": "runner-b" }))
    );
  });

  it("denies placing the other team's flag or safe zone", async () => {
    await seed({ teamAFlagPlaced: true });
    await assertFails(ref("flag-a-auth").update(move(1, { players, teamBFlagPlaced: true })));
    await assertFails(ref("runner-b-auth").update(move(3, { teamASafeZone: zone })));
  });

  it("denies placing a flag as a regular player", async () => {
    await seed();
    await assertFails(ref("runner-b-auth").update(move(3, { players, teamBFlagPlaced: true })));
  });

  it("denies moving a safe zone that is already set", async () => {
    await seed({ ...ready });
    await assertFails(
      ref("runner-b-auth").update(move(3, { teamBSafeZone: { ...zone, radius: 40 } }))
    );
  });

  it("denies oversized safe zones", async () => {
    await seed({ teamBFlagPlaced: true });
    await assertFails(
      ref("runner-b-auth").update(move(3, { teamBSafeZone: { ...zone, radius: 500 } }))
    );
  });

  it("denies starting before setup is done, or changing the zone while starting", async () => {
    await seed({ ...ready, teamBSafeZone: null });
    await assertFails(
      ref("runner-b-auth").update(move(3, { gameState: "active", "bubble.startTime": 99 }))
    );
    await seed({ ...ready });
    await assertFails(
      ref("runner-b-auth").update(move(3, { gameState: "active", "bubble.startRadius": 5 }))
    );
  });

  it("denies moving someone else's flag, two flags at once, or using another roster row", async () => {
    await seed({ ...ready, gameState: "active", flagCarriers: { "flag-b": "host-player" } });
    await assertFails(ref("runner-b-auth").update(moveFlag(3, "flag-b", {})));
    await assertFails(
      ref("runner-b-auth").update(
        moveFlag(3, "flag-a", { "flag-a": "runner-b", "flag-b": "runner-b" })
      )
    );
    await assertFails(
      ref("runner-b-auth").update(
        moveFlag(0, "flag-a", { "flag-b": "host-player", "flag-a": "host-player" })
      )
    );
  });

  it("denies members ending the game or picking a winner", async () => {
    await seed({ ...ready, gameState: "active" });
    await assertFails(ref("runner-b-auth").update(move(3, { winningTeam: "Team B" })));
    await assertFails(ref("runner-b-auth").update(move(3, { gameState: "ended" })));
  });

  it("denies outsiders", async () => {
    await seed({ ...ready, gameState: "active" });
    await assertFails(
      ref("stranger-auth").update(moveFlag(3, "flag-a", { "flag-a": "runner-b" }))
    );
  });
});
