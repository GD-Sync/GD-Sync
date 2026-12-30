# GD-Sync: Multiplayer Plugin for Godot 4

GD-Sync adds online multiplayer to your Godot 4 game. It is a plugin with a hosted backend, so you get lobbies, matchmaking, player synchronization, accounts, cloud storage and leaderboards without hosting servers or port forwarding. It works with GDScript and C#, and there is a free plan.

**[Website](https://www.gd-sync.com)** · **[Documentation](https://www.gd-sync.com/docs/getting-started)** · **[Tutorial](https://www.gd-sync.com/guides/godot-multiplayer-tutorial)** · **[Plans](https://www.gd-sync.com/plans)** · **[Discord](https://discord.gg/ZqzW2PEJVW)** · **[YouTube](https://www.youtube.com/@GD-Sync)**

<p align="center">
	<a href="https://www.gd-sync.com"><img src="https://cdn.prod.website-files.com/6446f1fc3506fe60c40890e9/69efaed8bd3adc4ec4c537e7_GDSyncThumbnail.avif" alt="GD-Sync, a multiplayer plugin for Godot 4" width="80%" /></a>
</p>

## Features

- **[Lobbies](https://www.gd-sync.com/docs/lobbies):** public and private lobbies with passwords, tags, player limits and a lobby browser. If the host leaves, another player becomes the host.
- **[Matchmaking](https://www.gd-sync.com/docs/matchmaking) and [parties](https://www.gd-sync.com/docs/parties):** match players by skill or tags, and let friends move between games together.
- **[Player synchronization](https://www.gd-sync.com/docs/custom-node-types):** nodes that synchronize properties, animations, physics, sounds and particles, with interpolation for smooth movement.
- **[Remote calls](https://www.gd-sync.com/docs/remote-calls):** call functions, emit signals, synchronize variables and spawn nodes on other clients.
- **[Voice chat](https://www.gd-sync.com/docs/custom-node-types):** add one node to let players talk, with optional 2D or 3D positional audio.
- **[Player accounts](https://www.gd-sync.com/docs/accounts):** registration, login, email verification, friends, invites and moderation.
- **[Cloud storage](https://www.gd-sync.com/docs/cloud-storage) and [leaderboards](https://www.gd-sync.com/docs/leaderboards):** store saves and scores online.
- **[Steam](https://www.gd-sync.com/docs/steam):** works together with GodotSteam, so players can join their Steam friends and log in with Steam.
- **[Custom statistics](https://www.gd-sync.com/docs/statistics):** record what players do in your game and view it on your dashboard.
- **[Network profiler](https://www.gd-sync.com/docs/general-information):** see what your game sends and receives, inside the Godot editor.
- **[Local multiplayer](https://www.gd-sync.com/docs/getting-started):** play on the same network, free and without an account.

GD-Sync supports Windows, macOS, Linux, Android, iOS and web exports. Players on different platforms can join the same lobby.

## Installation

You need Godot 4.6 or newer.

1. Open the **Asset Store** tab in Godot, search for **GD-Sync**, then download and install it. You can also get it from the [Godot Asset Store website](https://store.godotengine.org/asset/gd-sync/gd-sync-godot-multiplayer-plugin/), or copy the `addons` folder from this repository into your project.
2. Enable GD-Sync in **Project > Project Settings > Plugins**.
3. Create a [free account](https://www.gd-sync.com/signup) and an API key on the website.
4. Enter the public and private key in **Project > Tools > GD-Sync**. A new key can take up to 5 minutes to become active.

To try it without an account, skip steps 3 and 4 and use `GDSync.start_local_multiplayer()` instead of `GDSync.start_multiplayer()` in the example below.

## Quick start

This example puts two players in the same lobby and synchronizes their movement.

**1. Connect and join a lobby.** Add this script to a `Node2D` in your main scene:

```gdscript
extends Node2D

@export var player_scene : PackedScene

func _ready() -> void:
	GDSync.connected.connect(_on_connected)
	GDSync.connection_failed.connect(_on_connection_failed)
	GDSync.lobby_created.connect(_on_lobby_created)
	GDSync.lobby_creation_failed.connect(_on_lobby_creation_failed)
	GDSync.lobby_joined.connect(_on_lobby_joined)
	GDSync.start_multiplayer()

func _on_connected() -> void:
	GDSync.lobby_create("Test Lobby")

func _on_connection_failed(error : int) -> void:
	push_error("Unable to connect, error ", error)

func _on_lobby_created(lobby_name : String) -> void:
	GDSync.lobby_join(lobby_name)

func _on_lobby_creation_failed(lobby_name : String, error : int) -> void:
	# The other player was first, so join their lobby
	if error == ENUMS.LOBBY_CREATION_ERROR.LOBBY_ALREADY_EXISTS:
		GDSync.lobby_join(lobby_name)

func _on_lobby_joined(_lobby_name : String) -> void:
	# Spawn your player on every client, and make yourself the owner
	var player : Node = GDSync.multiplayer_instantiate(player_scene, self)
	GDSync.set_gdsync_owner(player, GDSync.get_client_id())
```

**2. Create the player.** Make a scene with a `CharacterBody2D`, a sprite and a collision shape. Add this script to the `CharacterBody2D`, and assign the scene to **Player Scene** in your main scene:

```gdscript
extends CharacterBody2D

func _physics_process(_delta : float) -> void:
	# Only move your own player
	if !GDSync.is_gdsync_owner(self): return
	velocity = Input.get_vector("ui_left", "ui_right", "ui_up", "ui_down") * 300.0
	move_and_slide()
```

**3. Synchronize the movement.** Add a `PropertySynchronizer` to the player scene. Select the `CharacterBody2D` as its **Node Path**, add `position` to **Properties**, set **Broadcast** to **When Owner** and enable interpolation.

**4. Run it twice.** In **Debug > Customize Run Instances**, enable multiple instances and set the amount to 2. Press play, and move each player with the arrow keys.

### Call a function on every client

Remote access is blocked by default, so expose a function before you call it remotely:

```gdscript
func _ready() -> void:
	GDSync.expose_func(open_door)

func _on_button_pressed() -> void:
	GDSync.call_func_all(open_door, 1.5)

func open_door(duration : float) -> void:
	print("The door opens in ", duration, " seconds")
```

### C#

Turn on **C# Support** in **Project > Tools > GD-Sync**. The same functions are then available through the static `GDSync` class, such as `GDSync.StartMultiplayer()`. See the [C# documentation](https://www.gd-sync.com/docs/csharp).

## Ready-made templates

The `GD-SyncTemplates` folder contains scenes you can place in your game and edit: a lobby browser, lobby room, matchmaking, party, friends list, scoreboard, text chat, cloud saves, leaderboards and account screens. See the [template instructions](GD-SyncTemplates/README.md).

For a complete example, open the [GD-Sync demo project](https://github.com/GD-Sync/GD-Sync-Demo-Project).

## Guides

- [Godot 4 multiplayer tutorial](https://www.gd-sync.com/guides/godot-multiplayer-tutorial): turn a single-player platformer into an online game
- [Godot lobby tutorial](https://www.gd-sync.com/guides/godot-lobby-tutorial): make a lobby browser, passwords and a ready button
- [Steam multiplayer in Godot](https://www.gd-sync.com/guides/godot-steam-multiplayer): use GD-Sync together with GodotSteam
- [Ranked matchmaking in Godot](https://www.gd-sync.com/guides/godot-ranked-matchmaking): make a matchmaking queue with an Elo rating
- [Godot web multiplayer](https://www.gd-sync.com/guides/godot-web-multiplayer): make multiplayer games for the browser
- [Multiplayer without port forwarding](https://www.gd-sync.com/guides/godot-multiplayer-without-port-forwarding): compare six ways to connect players
- [Fix laggy movement](https://www.gd-sync.com/guides/fix-godot-multiplayer-lag): find out why players stutter and make them move smoothly
- [GD-Sync vs Nakama vs Photon vs GodotSteam](https://www.gd-sync.com/guides/gd-sync-vs-nakama-vs-photon-vs-godotsteam): compare features, hosting and price
- [GD-Sync vs Godot's high-level multiplayer API](https://www.gd-sync.com/guides/gd-sync-vs-high-level-multiplayer): when to use which

## Is GD-Sync right for your game?

Players connect through relay servers that we manage. Your game logic runs on the players' devices, and one player is the host.

- **Good fit:** co-op games, party games, casual PvP, prototypes and game jams.
- **Not a good fit:** highly competitive PvP that needs an authoritative dedicated server to prevent cheating. GD-Sync does not support dedicated servers.

## Pricing

The free plan includes 5 GB of data transfer per month, 4 players per lobby and 25 MB of cloud storage. Paid plans start at $7 per month and support up to 16 players per lobby. Local multiplayer is always free. See [all plans](https://www.gd-sync.com/plans).

## Games made with GD-Sync

[Monkey Business](https://store.steampowered.com/app/2888940/Monkey_Business/) · [Hover Point](https://store.steampowered.com/app/4074780/Hover_Point/) · [Battle of the Bookworms](https://store.steampowered.com/app/4028110/Battle_of_the_Bookworms) · [Senet: Households](https://store.steampowered.com/app/3457490/Senet_Households/) · [Shinobi Duel](https://madhatstudio.itch.io/shinobi-duel)

## Help and feedback

Ask questions on [Discord](https://discord.gg/ZqzW2PEJVW). Report bugs and request features in the [GitHub issues](https://github.com/GD-Sync/GD-Sync/issues). Please include the log file from `user://GD-Sync/Logs` with a bug report.

## License

The plugin in this repository is open source under the [BSD 3-Clause License](LICENSE). The hosted GD-Sync service is covered by the [Terms of Service](https://www.gd-sync.com/terms) and [Privacy Policy](https://www.gd-sync.com/privacy-policy).
