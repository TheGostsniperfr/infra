# Repair one player (five evenings, test server)

One page for the evening itself. **Never run on the cluster.** Each step says what was tested.
`console` and `evening` are the two shell functions of [arffornia-five-evenings.md](arffornia-five-evenings.md). An operator can type the `console` commands in game, with a `/`.

**First:** ask what was lost, when and where. Look for a grave at the place of death. Write down what you give back.

## Give back an item

```sh
console "give <name> <mod:item> <count>"          # exact name: F3+H in game, then hover the item
```

- The player must be online. Command seen on the server, **not tested with a player**.
- A machine or a bag loses its content this way: give the content too.
- Lost by dying: GraveStone keeps each death. `console "restore <name> <death_id> add"` adds the items, `replace` empties the inventory
  first. The death id is on the obituary in the inventory. If the grave is still full, the items exist twice. Command seen on the server, **not tested**.

## Unblock a player

| Symptom | Do | State |
|---|---|---|
| Stuck in a block or falling | `console "tp <name> <x> <y> <z>"`, or a teammate: `tp <name> <teammate>` | not tested |
| Stuck in the tutorial | the player types `/tutorial leave` | command seen, not tested |
| A milestone was delivered but is not counted | `console "arffornia progression list <name>"`, then `console "arffornia progression add <name> <id>"`. It counts for the whole team | commands seen, not tested |
| A reward does not arrive | the player types `/arffornia shop claim_reward`. A reward stuck as "in progress" has no command: note it for the website | not tested |
| Disconnected at each join | read the log: `kubectl -n arffornia-slot logs deploy/arffornia-slot-minecraft -c arffornia-slot-minecraft --tail=200`, then restore this player, below | not tested |

`/arffornia admin reset` **erases** a player, on the website too. It is off during the five evenings.

## Restore one player, and nobody else

Puts back inventory, ender chest, position, XP and worn accessories as they were in a backup. The others keep playing.

1. The player leaves the server, and stays out until step 4.
2. Their UUID, in lower case with dashes: `kubectl -n arffornia-slot exec deploy/arffornia-slot-minecraft -c arffornia-slot-minecraft -- cat /data/usercache.json`
3. ```sh
   evening list
   evening player <backup> <uuid> | kubectl -n $NS exec -i $D -c arffornia-slot-minecraft -- \
     env RCON_CLI=rcon-cli bash /scripts/evening.sh put-player <uuid>
   ```
   The first command only reads the backup, the second one writes from the server's own container.
   It refuses a player who is online and keeps the current file next to the new one. **Tested locally** with a made-up player file, not with a real player.
4. The player joins and checks.

**It does not touch** chests, machines, claims, the team, or the progression on the website. What they stored in a chest since the
backup now exists twice: agree on it with them.

## When everybody must go back

Only for a broken world, never for one player: "Go back" in [arffornia-five-evenings.md](arffornia-five-evenings.md).
