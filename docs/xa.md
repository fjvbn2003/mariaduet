# Why is one order waiting on two servers?

[한국어](xa.ko.md) · [Writer handoff](operations.md#one-application-writer) · [Two-guest readings](../test/results/ubuntu/prepared-xa.json)

Order 1 was on file. We sent order 2 to A once. Imagine a checkout waiting on
a payment decision. The app prepared the transaction for a later commit or
rollback, then disconnected. A fresh connection to either server saw only
**order 1**.

We closed both servers to app writes. There were no app sessions left.
Reported replication lag was zero seconds. Both servers refused order 3
from the same login with error 1290. What happened to order 2?

![A and B both showed the same pending order. After rollback, each server showed order 1. After commit, each showed orders 1 and 2.](xa.svg)

[MariaDB XA](https://mariadb.com/docs/server/reference/sql-statements/transactions/xa-transactions)
lets a transaction manager coordinate work across resources. A transaction
that reached `XA PREPARE` can outlive its connection. In this test all four
fields of the two `XA RECOVER` rows matched. We also matched the transaction
ID to our test order. **Adding the two counts would count it twice.**
Equal counts alone cannot establish a match.

## Before opening a writer

The Duet Lab `v0.1.0-rc.2` bundle predates this check.
Look for `--check-xa` in `bin/mariaduet check --help`. These commands
use the default container name on `main`. If you chose another name, supply
`--name` for the local container. Run both checks on each host.

1. Block new requests and retries. Drain connection pools. Pause jobs and
   administrative writes. Check `read_only` on both servers and verify
   that the actual app account cannot write. Keep the independent block
   in [the handoff procedure](operations.md#one-application-writer) in place.
2. Compare the two results on the same host.

   ```sh
   bin/mariaduet check --writer none --json
   bin/mariaduet check --writer none --check-xa --json
   ```

   The first command passed in both trials. While order 2 was pending,
   the second command exited with code 1. Here are the reasons and metrics
   from that response.

   ```json
   {
     "reasons": ["local_xa_pending", "peer_xa_pending"],
     "metrics": {"lag_seconds": 0, "local_prepared_xa": 1, "peer_prepared_xa": 1}
   }
   ```

3. Hold the handoff if any transaction is pending. Compare the transaction
   manager's log with the reply recorded by the app. Inspect identifiers only
   in an authorized session. Keep them out of issue reports and metrics.
   If the decision is missing, keep retries blocked and leave the transaction
   for the transaction manager's recovery procedure.
4. Once the transaction manager has finished, check both servers again.
   Reconcile the orders, payments and replies to customers. An operator
   decides whether to open a writer.

| Observation | How to read it |
| --- | --- |
| `local_xa_pending` or `peer_xa_pending` | This server reports prepared transactions. |
| `local_xa_unknown` or `peer_xa_unknown` | The query failed, the reply was incomplete or the probe saw a change. A missing count is unknown. |
| `local_unavailable` or `peer_unavailable` | Restore contact and repeat the checks from both hosts. |
| Both counts are 0 and `healthy` is `true` | Neither server reported a prepared transaction during its check. Read the rows to tell commit from rollback. |

`local` is where you ran the command. `peer` is the other server.
The probes take separate readings. They cannot rule out ordinary open
transactions, XA work that has yet to reach the prepared state, or a
new privileged write. `check` never decides a transaction or promotes
a server. `serve` keeps its existing behavior.

## Run the experiment

From the repository root on an [isolated test host](../CONTRIBUTING.md),
run the following scenario. It creates two containers and temporary
volumes. Keep production data off this host.

```sh
test/scenarios.sh t19
```

The first trial rolls order 2 back. Once only order 1 remains, the test
prepares a fresh order 2 and commits it. The test coordinator applies
each decision on A alone.

| Trial | Order IDs on A | Order IDs on B | Final pending counts A · B |
| --- | --- | --- | --- |
| Rollback | 1 | 1 | 0 · 0 |
| Commit | 1, 2 | 1, 2 | 0 · 0 |

The [two-guest readings](../test/results/ubuntu/prepared-xa.json) came from
a separate run on two Ubuntu 24.04.5 VMs, each with MariaDB 11.8.10 and
bidirectional GTID replication. The app could only `SELECT` and `INSERT`
on the orders table. The test had no payment service or customer reply.
