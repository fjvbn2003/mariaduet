# Verify the inventory as well as the rows

A comparison can only see what still exists. In a control run on an
empty pair, `verify` reported a match over zero tables. In a second case
both hosts lost an audit table. The remaining orders table matched.

## Reproduce

Use two disposable MariaDB instances with replication caught up. In
a test database named `shop`, create the orders and audit tables and
write a single order. Check that both tables exist on both sides, even
though the audit table has no rows.

```sh
bin/mariaduet verify --database shop --require-table shop.orders \
  --require-table shop.audit --wait 30 --json
```

| Test | Observed result |
| --- | --- |
| Fresh pair without a user table | 2, `cannot_compare` |
| Both required tables present, one order, zero audit rows | 0, two tables |
| Audit table missing on both, no required names supplied | 0, just the remaining table |
| Same state with both names required | 2, `cannot_compare` |
| Both sides have an empty table with different column types | 1, a structure difference |

Run `make test T="t01 t11"` on an isolated host for the automated
[selection and structure cases](../scenarios.sh). We repeated the suite with
MariaDB 11.8.10, including rejection when both nodes are missing the
same required table.

| Test host | Scenarios | [Host directory](../hostdir.sh) |
| --- | --- | --- |
| macOS arm64, Docker 29.7.2 | 103 passed | — |
| Ubuntu x86_64, Docker 29.1.3 | 103 passed | 7 passed |
| Rocky Linux x86_64, rootless Podman 5.8.2 | 108 passed | 7 passed |

The container restart on the same host directory preserved a row
written on the other server during the interruption. Both servers ended
with 10,002 rows. The Docker runs skip the systemd Quadlet case.
The table counts checks. The host directory experiment ran on Linux.

An inventory is useful only if it comes from outside the two live
schemas. Use the list approved with the application migration. Inspect
grants, foreign keys, views, triggers and acknowledged operations
separately. The comparison reads each side independently and its row
digests can collide. [Operator guide](../../docs/operations.md).

CLI SHA-256 `756ad87ae55230a82275e47d6034b7e2b3bc23e627ec055056b460b5217ad902`

## 한국어

두 서버에서 감사 테이블이 함께 사라지면 남아 있는 주문 테이블끼리는 일치합니다.
애플리케이션 마이그레이션에 포함된 필수 테이블 목록을 별도로 보관하고 `--require-table`로
각 이름을 지정하세요. 양쪽에서 필수 이름이 빠졌거나 비교 가능한 테이블이 전혀 없으면
2로 중단했습니다. 두 테이블이 모두 비어 있어도 열 형식이 다르면 1을 반환했습니다.

독립적으로 실행한 읽기 결과와 집계 해시가 같아도 권한, 외래 키, 뷰, 트리거,
고객에게 성공으로 응답한 거래는 별도로 확인해야 합니다. [운영 가이드](../../docs/operations.ko.md)
