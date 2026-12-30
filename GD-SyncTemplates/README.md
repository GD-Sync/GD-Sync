# GD-Sync Templates

Drag a scene into your own scene and change its settings in the inspector. Feel free to edit the templates, plugin updates don't touch this folder.

| Template | Scene | What it does | Needs |
| --- | --- | --- | --- |
| Accounts | `Accounts/create_account.tscn`, `Accounts/login.tscn` | Create an account and log in | Database |
| Cloud save | `CloudSave/cloud_save.tscn` | Save slots stored on the player's account | Database, login |
| Friends | `Friends/friends.tscn` | Friend requests, who is online and in which lobby, invitations to a lobby or party | Database, login |
| Leaderboards | `Leaderboards/leaderboard_browser.tscn` | Shows the pages of a leaderboard | Database |
| Lobby browser | `LobbyBrowser/lobby_browser.tscn` | Lists public lobbies | |
| Lobby room | `LobbyRoom/lobby_room.tscn` | Player list, ready button, kick and start for the host | |
| Matchmaking | `Matchmaking/matchmaking.tscn` | Finds a match, with search status and cancel | |
| Party | `Party/party.tscn` | Create a party, join by code, invite and manage members | |
| Scoreboard | `Scoreboard/scoreboard.tscn` | Score and ping of every player | |
| Text chat | `TextChat/text_chat.tscn` | Chat with everyone in the lobby | |

Templates that need a database only work if your API key is linked to one. Use `GDSync.player_set_username()` to set the name shown in the lobby room, scoreboard and party.

To use a template in another project, copy it to the same `res://GD-SyncTemplates/` path.

## Lobby room
Place it below your other menu nodes so it is drawn on top. Set **Game Scene** to the scene that opens when the host presses Start, or leave it empty and use the signal:
```gdscript
$LobbyRoom.start_pressed.connect(func(): GDSync.change_scene("res://game.tscn"))
```

## Matchmaking
To match on skill or add lobby data, change `create_request()` in `matchmaking.gd`.

## Friends
Lobby and party invitations show up here. If a friend's game crashes, it can take about 6 minutes before they show as offline.

## Scoreboard
```gdscript
GDSync.player_set_data("Score", score)
```

## Cloud save
```gdscript
$CloudSave.saving.connect(func(_slot): $CloudSave.save_data = {"Level" : level})
$CloudSave.loaded.connect(func(_slot, data): level = data["Level"])
```
Use `await $CloudSave.save_slot(1)` to save from code.
