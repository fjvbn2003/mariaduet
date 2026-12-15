# The replication threads are running. Do the rows match?

[Observations and source hashes](replication-modes.json) · [Scenarios t03 and t04](../scenarios.sh) · [한국어](#한국어)

On a disposable MariaDB 11.8.10 pair we separated the two servers and
made the same conflicting changes under two native
[replication modes](https://mariadb.com/docs/server/ha-and-performance/standard-replication/replication-and-binary-log-system-variables#slave_exec_mode).
This deliberately gave both test clients writes. In a service with one
writer, start both sites [read-only](application-writer.md) and verify
the application grant before allowing traffic.

| After reconnecting | `--on-conflict continue` | `--on-conflict stop` |
| --- | --- | --- |
| MariaDB setting | `IDEMPOTENT` | `STRICT` |
| Both insert key 20 | Each copy holds the opposite site's row | SQL threads stop on 1062 |
| Later unrelated rows | Applied on both | Held back on both |
| Operator action in the fixture | Inspect the differences and choose site 1 | Review the error, resume, compare and choose site 2 |
| After explicit repair and verification | Matching rows | Matching rows |

In t03 both sides also changed key 10. `status` reported healthy
replication. `verify` found two different rows, keys 10 and 20. Choosing
site 1 kept the values written at site 2 because replication had already
swapped them. Choose by inspecting actual rows. Preserve both versions
before any change. In t04 `resume` temporarily allowed the incoming
changes and restored strict mode. A resumed channel still needed a data
comparison. Strict mode alone cannot detect every concurrent update.

Use `test/scenarios.sh t03 t04` on a dedicated Docker host. Each scenario
uses a fresh pair and destroys its fixtures. The pair uses MariaDB's GTID
replication. The separate Galera experiment below uses different keys on
each side. Neither experiment covers semisynchronous replication.

## 한국어

두 서버의 연결을 끊고 같은 키를 양쪽에서 삽입했습니다. 기본 `continue`
모드에서는 복제 상태가 정상이었지만 같은 키로 삽입한 행과 동시 갱신한 행
두 개가 서로 바뀌었습니다. 1번 서버를 선택하면 실제로는 2번 서버가 쓴
값을 남기게 됩니다. `stop` 모드에서는 중복 키 오류 1062로 양쪽 SQL
스레드가 멈춰 뒤이은 다른 행의 변경도 전달되지 않았습니다. 재개 후에도
검증하고 남길 값을 정해야 합니다.

두 모드 모두 수리 뒤에는 두 서버의 데이터가 일치했습니다. 핵심 서비스에서는 양쪽을
읽기 전용으로 시작하고 운영자가 한쪽에만 쓰기를 허용하세요. 수리하기
전에 두 원본을 별도로 보존하세요.

## Two votes, two different keys

[Observed states and source hashes](galera.json) · [Test code](../compare_galera.py) · [한국어](#두-표와-서로-다른-키)

Should a disconnected site still take an order? We pinned the same
MariaDB 11.8.10 image for two fresh pairs on one host. We ran one pair
at a time, with no third vote. Both servers had row 1. We detached both
ends of the replication network, kept the servers running and verified
the state below before inserting key 2 on A and key 3 on B.

| System | Confirmed state on A and B | INSERT on A / B | Final IDs on each |
| --- | --- | --- | --- |
| mariaduet, default two writable GTID peers | Both receiver threads connecting | Success / success | 1, 2, 3, 4 |
| Galera 26.4.29, one vote each | Both non-Primary, `wsrep_ready=OFF` | WSREP 1047 / 1047 | 1, 4 |

We checked both the [votes and quorum settings](https://mariadb.com/docs/galera-cluster/high-availability/understanding-quorum-monitoring-and-recovery)
and the [server status](https://mariadb.com/docs/galera-cluster/reference/galera-cluster-status-variables).
Only the specific WSREP refusal counted. Both local GTID inserts had to
be readable alongside the base row. We restored the link, waited for
both peers and inserted key 4 on A. We compared **all** rows and values
on both nodes. The same Galera members reconnected without a forced
bootstrap. No node was promoted.

This was an abrupt partition. An orderly departure or the loss of a
disk needs its own test. One isolated insert on each site says nothing
about whether two orders can safely claim the last item in stock. Use
a single authorized writer and stop for review if ownership is uncertain.
If writes must stop whenever either vote disappears in a partition,
test two equal Galera voters with your application.

Run `MARIADUET_RUNTIME=docker make compare` or
`MARIADUET_RUNTIME=podman make compare` with Python 3.9 or later on a
disposable host. Allow an image pull. The fixture uses the same reserved
test network and loopback ports as the scenarios. Run it separately.
The Ubuntu 24.04.5 trials with Docker 29.1.3 and rootless Podman 4.9.3
gave the same results. In an earlier Podman trial detaching only one
endpoint left both members in a primary component. We excluded that run
and now require both server states before attempting the two writes.

## 두 표와 서로 다른 키

연결이 끊긴 매장에서도 주문을 받아야 할까요? 같은 MariaDB 11.8.10 이미지로
두 노드씩 차례로 실행했습니다. 키 1이 양쪽에 있음을 확인한 뒤 두 노드 모두
복제망에서 분리했습니다. 양쪽 서버 상태를 확인하고 A에는 키 2, B에는 키 3을
삽입했습니다. 세 번째 투표자와 자동 승격은 없었습니다.

| 구성 | 분리 후 확인한 상태 | A와 B의 쓰기 | 재연결 후 양쪽의 키 |
| --- | --- | --- | --- |
| 기본 mariaduet, GTID 양방향 | 양쪽 수신 스레드 재연결 중 | 양쪽 성공 | 1, 2, 3, 4 |
| Galera 26.4.29, 각 1표 | 양쪽 non-Primary, `wsrep_ready=OFF` | 양쪽 WSREP 오류 1047 | 1, 4 |

복제망을 복구하고 양쪽이 다시 연결된 뒤 A에 키 4를 넣고 전체 행과 값을
대조했습니다. Galera는 강제 부트스트랩 없이 같은 두 서버가 다시 연결됐습니다.
Ubuntu의 Docker와 루트리스 Podman에서 결과가 같았습니다. Podman에서
한쪽 연결만 끊었을 때 두 서버가 여전히 서로를 보던 실행은 제외했습니다.

갑작스러운 통신 단절을 시험했습니다. 정상 종료와 디스크 유실은 별도 시험이
필요합니다. 서로 다른 주문 번호 두 건을 받아도 마지막 재고 하나를 양쪽에
판매할 위험은 남습니다. 쓰기 주체가 불명확할 때는 주문을 중단하고 운영자가
확인하세요. 통신이 끊겼을 때 양쪽에서 쓰기가 멈춰야 한다면 동일한 투표권을
가진 Galera 두 대도 애플리케이션과 함께 시험하세요.

전용 호스트에서 `MARIADUET_RUNTIME=docker make compare` 또는
`MARIADUET_RUNTIME=podman make compare`로 재현할 수 있습니다.
Python 3.9 이상과 고정된 이미지가 필요합니다. 다른 시나리오와 동시에
실행하면 같은 네트워크와 로컬 포트를 사용합니다.
