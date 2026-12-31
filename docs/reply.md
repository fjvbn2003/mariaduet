# Should we send 169 again?

[한국어](reply.ko.md) · [Three recorded runs](../test/results/ubuntu/client-reply.json) · [Test script](../test/scenarios.sh)

The client got a reply for 168. Then the connection closed. We restarted A
and looked up 169 on each server. **One row on A, one on B.** Both copies
had the same key. Retrying under a new key could do the work twice.

![Trial two. The last client reply was 168. After restart we found one row for 169 on A and one on B.](reply.svg)

## Three dropped connections

Each trial started at 1 in an empty table. The last two columns count the
rows for the next key on each server after A restarted.

| Trial | Last reply | Rows per server | Next key | A | B |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 165 | 165 | 166 | 0 | 0 |
| 2 | 168 | 169 | 169 | 1 | 1 |
| 3 | 172 | 172 | 173 | 0 | 0 |

In trials one and three the next key was absent. All three trials retained
every key the client recorded. Three trials cannot establish a loss rate
or a recovery time limit.

## Before retrying

1. Pause automatic retries for the request. Find its original ID. We sent
   consecutive numbers starting at 1, so we knew what to look up. Get the
   actual ID from your application.
2. Read the same key on each node. Compare the request details and the
   outcome. For payments, check the processor's record as well. This is
   the query we ran in trial two.

   ```sql
   SELECT count(*) FROM app.k WHERE id = 169;
   ```

3. If the work is complete, return the existing result. If only one node
   has the row or the records disagree, keep both copies and hold the
   handoff. Even when neither has it, the original transaction may still be
   running. Establish its outcome first. Only retry under the original ID
   through a path that prevents duplicate work.

## What counted as a reply

The client ran in B's container and connected to A. It sent these two
statements in order for each key.

```sql
INSERT INTO app.k VALUES (169);
SELECT 169;
```

We counted a reply when the client recorded the result of the second
statement in a file. The last complete line alone cannot tell us where
the connection broke or whether another INSERT took effect. B also sends
[replication acknowledgements](../README.md#a-receipt-before-a-row-is-visible), which measure something else.

## Run the trial

Use a disposable Linux environment with Python 3.9 or later and Podman or
Docker. Run from the repository root. The script starts a test pair and
kills A during writes. Keep it away from live services.

```sh
bash test/scenarios.sh t06 t06 t06
```

Read `first key without a reply` for the next key and the two counts.
The numbers can change on each run. Even if all three trials report
`verify says IDENTICAL`, the client's last reply may trail the last row.

We ran MariaDB 11.8.10 under rootless Podman 4.9.3 in one Ubuntu 24.04 VM.
We killed A's process. Host power loss, disk loss and payment processing
were outside the trial. [Pending XA work](xa.md) · [One writer](operations.md#one-application-writer)
