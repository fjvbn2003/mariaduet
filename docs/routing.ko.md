# 클라이언트를 쓰기 서버로 보내기

[English](routing.md) · [쓰기 서버 한 대만 열기](operations.ko.md#one-application-writer) · [모니터링](operations.ko.md) · [처음으로](../README.ko.md)

`mariaduet serve`는 노드 한 대의 상태를 HTTP 상태 검사로 알려 줍니다. 두 노드에 모두
묻는 로드 밸런서는 [쓰기 서버를 바꾼](operations.ko.md#one-application-writer) 뒤에도
설정을 고치지 않고 새 쓰기 서버를 따라갑니다. `serve`는 읽기만 합니다. 서버를 열거나
닫지 않고, 클라이언트를 옮기거나 설정을 바꾸지도 않습니다.

## 라우팅은 격리가 아닙니다

> - **다른 서버를 열기 전에 이전 쓰기 서버부터 닫거나 격리하세요.** 둘 다 열려 있는데
>   서로 볼 수 없으면 양쪽 모두 `/writer`에 200을 답합니다. 어느 쪽도 상대의 상태를
>   알 수 없기 때문입니다.
> - 503은 로드 밸런서가 새 연결을 보내지 않게 할 뿐입니다. 서버 주소를 아는
>   클라이언트는 직접 접속할 수 있고, `READ ONLY ADMIN` 권한이 있는 계정은 쓸 수도
>   있습니다.
> - **이미 열린 세션은 누군가 끊을 때까지 남습니다.** 로드 밸런서가 끊어야 합니다
>   (HAProxy에서는 `on-marked-down shutdown-sessions`).
> - 응답은 보통 `--interval`만큼 지난 상태입니다. 이 노드에 대한 조회가 멈추면 조회를
>   포기할 때까지 마지막 응답이 남습니다. 그래도 `--stale-after`보다 오래 남지는
>   않습니다.
> - 방금 닫은 서버가 잠깐 200을 답할 수 있습니다. 그동안에도 일반 계정의 쓰기는 오류
>   1290으로 거절합니다.

## 실행하기

서버마다 하나씩, 노드를 시작한 계정으로 실행합니다.

```sh
bin/mariaduet serve                              # 127.0.0.1:8306 에서 응답
bin/mariaduet serve --listen 192.0.2.11:8306     # 로드 밸런서가 다른 장비에 있을 때
curl -i http://127.0.0.1:8306/writer
```

로그인과 TLS가 없습니다. 이 포트에 닿는 사람은 누구나 상태를 볼 수 있습니다. 루프백이나
사설 주소를 쓰고 방화벽에서 로드 밸런서만 허용하세요. IPv6 주소는 `--listen '[::1]:8306'`처럼
대괄호로 묶습니다.

| 경로 | 200을 답하는 조건 | 그 밖에는 |
| --- | --- | --- |
| `/writer` | 이 노드가 최근에 응답했고 일반 계정의 쓰기를 받습니다(`read_only=OFF`, 전역 읽기 잠금 없음). 쓰기 서버가 한 대인 구성에서는 상대가 열려 보이지 않아야 합니다. | 503 |
| `/ready` | 이 노드가 상대의 변경을 적용하고 있고 지연이 `--max-lag-seconds` 이내입니다. 쓰기 서버가 한 대인 구성에서는 쓰기 서버도 200을 답합니다. | 503 |
| `/health` | 두 노드가 `mariaduet check`와 같은 검사를 통과합니다. 쓰기 서버가 한 대인 구성에서 둘 다 열려 있으면 실패합니다. 경보용이며 라우팅에는 쓰지 않습니다. | 503 |
| `/state` | 항상 답합니다. 두 노드의 모드와 지연, 응답이 지난 시간, 모든 원인을 담은 JSON입니다. | |

`GET`, `HEAD`, `OPTIONS`의 상태 코드는 같습니다. 다른 경로는 404, 다른 메서드는 405, 8 KiB를
넘는 요청은 431, 5초 넘게 걸리는 요청은 408입니다. 동시에 64개까지 연결을 받고, 넘는 연결은
바로 닫습니다.

### 쓰기 서버가 한 대인지 두 대인지

`--read-only`로 시작한 노드는 쓰기 서버를 한 대만 여는 구성으로 봅니다. `serve`가 스스로
알아내고 `/state`에 `"one_writer": true`로 표시합니다. 이 옵션 없이 시작했지만 한 대에만
쓰는 구성이라면 양쪽 `serve`에 `--one-writer`를 붙이세요.

- **한 대만 쓸 때.** 두 서버가 모두 열려 있고 서로 보이면 양쪽 다 `/writer`에 503을
  답합니다. 한쪽을 닫으세요. 응답이 끊겼다가 돌아온 서버는 상대에게 먼저 물어본 뒤에야
  다시 200을 답합니다. 그사이 상대가 열렸을 수 있기 때문입니다. 조회 한 번을 놓친 것은
  끊긴 것으로 보지 않고 바로 다시 조회합니다.
- **양쪽에 쓸 때**(`up`의 기본값). 서로 볼 수 없는 동안에도 두 서버 모두 `/writer`에 200을
  답합니다. 양방향 구성은 원래 이렇게 쓰는 것이고, [그 대가](../README.ko.md#배포-전-확인-사항)도
  있습니다.

상대가 응답하지 않아도 열려 있는 쓰기 서버는 계속 200을 답합니다. 그러지 않으면 한 대가
멈췄을 때 양쪽의 쓰기가 모두 멈춥니다. 열려 있는 것으로 보였던 상대는 그 응답이
`--stale-after`보다 오래될 때까지 열린 것으로 봅니다. 이전 쓰기 서버가 열린 채로 사라졌다면
새로 연 노드가 200을 답하기까지 그만큼 걸릴 수 있습니다.

### 원인

503의 원인은 본문과 `/state`에 나옵니다.

| 원인 | 의미 |
| --- | --- |
| `read_only` | 일반 계정의 쓰기를 닫아 둔 서버입니다. |
| `two_writers` | 한 대만 열려 있어야 하는데 둘 다 열려 있습니다. 양쪽 모두 503을 답합니다. |
| `peer_unchecked` | 이 노드가 막 응답하기 시작했고, 그 뒤로 아직 상대를 조회하지 못했습니다. |
| `writes_blocked` | 열려 있지만 쓰기를 붙잡아 두거나 거절합니다. `FLUSH TABLES WITH READ LOCK`, `innodb_read_only`, `tx_read_only` 때문입니다. |
| `local_unavailable` | 이 노드에 대한 마지막 조회가 실패했습니다. |
| `local_stale` | `--stale-after` 안에 끝난 조회가 없습니다. |
| `node_identity` | 상대 주소가 이 노드로 되돌아옵니다. |
| `not_configured` | 이 노드에서 `join`이 끝나지 않았습니다. |
| `partly_filled` | 상대에서 데이터를 복사하는 중이거나 [복사가 중간에 끊겼습니다](operations.ko.md#if-filling-an-empty-node-breaks-off). |
| `replication_stopped`, `wrong_source` | 상대를 따라가지 않습니다. |
| `lag_exceeded`, `lag_unknown` | 허용한 지연을 넘었거나 MariaDB가 지연을 알려 주지 않습니다. |

`/health`의 원인 이름은 [`check`](operations.ko.md)와 같습니다.

### 알아채지 못하는 것

- 가득 찬 디스크, 부족한 권한, 백업 도구가 쓰는 `BACKUP STAGE BLOCK_COMMIT`에 막힌 커밋.
  조회할 때 아무것도 커밋하지 않기 때문입니다.
- `max_connections` 초과는 확실히 알아채지 못합니다. 한도에 이르면 조회도 거절될 수 있어서
  `/writer`가 200과 503 사이를 오갑니다.
- 자기 장비가 절전에 들어갔거나 가상 머신이 일시 정지했던 일. 그동안 단조 시계도 멈출 수
  있어서, 다시 움직이면 옛 응답이 최근 것으로 보입니다. 열려 있던 서버는 상대를 다시 조회할
  때까지 200을 답할 수 있습니다. 시험하지 않았습니다.
- 특별한 권한으로 쓰는 계정. 어떤 계정이 쓸 수 있는지가 아니라 `read_only` 값을 보고
  답합니다.
- 서로 다른 행. `verify`로 확인하세요.
- 방금 끊긴 복제 연결. MariaDB는 연결을 포기할 때까지 지연을 0으로 보고합니다. 기본값으로는
  10초(`--net-timeout`)이고, 그동안 `/ready`도 200입니다.
- 열린 서버가 하나도 없는 상태. 두 서버를 모두 재시작한 뒤가 그렇습니다. 이때도 `/health`는
  200이므로 경보는 `check --writer 1`이나 `/writer`에 거세요.

| 옵션 | 기본값 | |
| --- | --- | --- |
| `--listen HOST:PORT` | `127.0.0.1:8306` | |
| `--interval S` | 2 | 노드마다 조회하는 간격(초)입니다. |
| `--stale-after S` | 10 | 이보다 오래된 응답은 없는 것으로 봅니다. `--interval`의 두 배 이상이어야 합니다. |
| `--max-lag-seconds N` | 제한 없음 | `/ready`와 `/health`에 적용합니다. |
| `--one-writer` | 시작 방식에 따름 | 위 설명을 보세요. |

조회 한 번에 컨테이너 안에서 `mariadb` 클라이언트 하나가 실행됩니다. HTTP 요청은 마지막
결과만 읽고 새 조회를 시작하지 않습니다. 응답 없이 멈춘 조회는 컨테이너 안에서도 끝냅니다.

## systemd 사용자 유닛으로 실행하기

> 아직 실행해 보지 않았습니다.

`~/.config/systemd/user/mariaduet-serve.service`를 만들고 실제 경로와 주소를 넣습니다.

```ini
[Unit]
Description=mariaduet checks for a load balancer

[Service]
ExecStart=/usr/bin/python3 %h/mariaduet/bin/mariaduet serve --listen 192.0.2.11:8306
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now mariaduet-serve
loginctl enable-linger "$USER"
journalctl --user -u mariaduet-serve     # 응답이 바뀔 때마다 한 줄
```

이 유닛은 부팅할 때 자동으로 시작해도 됩니다. 노드가 실행되기 전에는 503을 답합니다. 노드를
대신 시작하거나 쓰기를 열지는 않습니다.

## HAProxy

> 아직 실행해 보지 않았습니다. `serve`를 시험한 환경에 HAProxy가 없었습니다.
> `haproxy -c -f haproxy.cfg`로 파일을 검사하고, 사용하기 전에 쓰기 서버 전환을 연습하세요.

쓰기 서버가 한 대일 때의 설정입니다.

```text
global
    maxconn 4096

defaults
    mode tcp
    timeout connect 3s
    timeout check 3s
    timeout client 1h
    timeout server 1h

frontend mariadb_write
    bind 127.0.0.1:3307
    # Two servers that are both open and cannot see each other. Take no new clients.
    tcp-request connection reject if { nbsrv(mariadb_writer) gt 1 }
    default_backend mariadb_writer

backend mariadb_writer
    option httpchk GET /writer
    http-check expect status 200
    default-server check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306

# The closed server lags. Use this port only for reads that may be old.
frontend mariadb_read
    bind 127.0.0.1:3308
    default_backend mariadb_ready

backend mariadb_ready
    option httpchk GET /ready
    http-check expect status 200
    default-server check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306
```

- `tcp-request connection reject` 줄은 두 서버가 모두 열린 채 서로 볼 수 없을 때 새
  클라이언트를 받지 않습니다. 이미 열려 있던 세션은 그대로 남습니다.
- 닫아 둔 서버는 뒤처집니다. 3308 포트는 오래된 값을 읽어도 되는 조회에만 쓰세요.
- 애플리케이션이 있는 장비나, 애플리케이션만 닿을 수 있는 주소에서 받으세요.
- MariaDB에는 로드 밸런서의 주소가 클라이언트 주소로 보입니다. 앱 계정의 호스트를 그 주소에
  맞추세요.
- `on-marked-down shutdown-sessions`는 이전 쓰기 서버로 열린 세션을 끊습니다. 커밋 중이던
  클라이언트는 결과를 알 수 없는 것으로 보고 확인해야 합니다.
- `fall`은 2 이상으로 두세요. 조회 한 번을 놓치면 0.1초쯤 503을 답합니다. 검사 한 번이
  실패했다고 멀쩡한 쓰기 서버의 세션을 끊으면 안 됩니다.
- 상대가 응답하지 않는 동안 쓰기 서버의 `serve`를 재시작하면 2초쯤 503을 답합니다. 그 사이에
  검사가 두 번 들어가면 HAProxy가 세션을 끊습니다. 먼저 `fall`을 올리거나 상대가 돌아온 뒤에
  재시작하세요.
- 이 설정에서는 서버를 `backup`으로 지정하지 마세요. 둘 다 열려 있어도 HAProxy가 한 대로
  세기 때문에 `reject` 줄이 동작하지 않습니다.
- 쓰기 서버가 멈췄고 아직 다른 서버를 열지 않았다면 읽기 포트에도 연결할 서버가 없습니다.
  닫아 둔 서버가 더는 변경을 받지 못하기 때문입니다.

양쪽에 쓰는 구성에서는 `reject` 줄을 빼세요. 평소에 모든 클라이언트가 같은 노드를 쓰게
하려면 한 대를 `backup`으로 지정합니다. 돌아온 노드는 밀린 변경을 다 적용하기 전에도
`/writer`에 200을 답합니다. 그 노드로 돌아간 클라이언트가 오래된 행을 읽고 새 값을 덮어쓸
수 있습니다. 이것이 문제가 되면 쓰기 서버를 한 대만 여세요.

## keepalived

> 같은 이유로 아직 실행해 보지 않았습니다.

keepalived는 주소 하나를 두 서버 사이에서 옮깁니다. 쓰기 서버가 한 대인 구성에서 사용하세요.
양쪽에 같은 파일을 두고, 두 번째 서버에서는 `unicast_src_ip`와 `unicast_peer`의 주소를
맞바꿉니다.

```text
global_defs {
    script_user nobody
    enable_script_security
}

vrrp_script mariadb_writer {
    script "/usr/bin/curl -fsS -o /dev/null -m 2 http://127.0.0.1:8306/writer"
    interval 2
    timeout 3
    fall 2
    rise 1
}

vrrp_instance mariadb {
    state BACKUP
    nopreempt
    interface eth0
    virtual_router_id 63
    priority 100
    advert_int 1
    unicast_src_ip 192.0.2.11
    unicast_peer {
        192.0.2.12
    }
    virtual_ipaddress {
        192.0.2.10/24
    }
    track_script {
        mariadb_writer
    }
}
```

- 스크립트에 `weight`가 없으므로 검사에 실패한 서버는 주소를 내려놓습니다. 양쪽 모두
  `nopreempt`를 켠 `BACKUP`으로 시작하므로, 돌아온 서버가 주소를 다시 가져가지 않습니다.
- keepalived는 세션을 끊지 않습니다. 주소가 옮겨 가면 그 주소로 연결했던 클라이언트는 자기
  제한 시간까지 기다립니다. 클라이언트에 시간 제한과 TCP keepalive를 설정하거나, 이 주소 뒤에
  HAProxy를 두세요.
- 서로 끊긴 두 서버가 모두 열려 있으면 양쪽이 같은 주소를 가집니다.
- 이 주소를 `--peer`에 쓰지 마세요. 노드가 자기 자신에게 접속하게 됩니다.
- `--publish 192.0.2.11:3306:3306`으로 연 포트는 192.0.2.10으로는 응답하지 않습니다. HAProxy가 그
  주소에서 받게 하거나, 그 주소까지 포함해 게시하고 방화벽에서 포트를 제한하세요.

## 시험한 범위

`test/scenarios.sh`의 `t15`부터 `t17`까지는 한 장비에서 실행한 실제 MariaDB 11.8.10 노드 두 대에
`serve`를 하나씩 띄웁니다. 쓰기 서버 전환, 둘 다 열린 상태, 전역 읽기 잠금, 얼어붙거나
멈추거나 강제 종료된 서버, 끊긴 연결, 놓친 조회, 양쪽에 쓰는 구성을 확인했습니다. 시간은
[한 번 실행한 로그](../test/results/routing-arm64-docker.log)에 있습니다. `t15`와 `t16`은
`--interval 0.5 --stale-after 3`을 씁니다. 기본값을 쓰는 `t17`의 결과는 다음과 같습니다.

| 상황 | 응답이 바뀌기까지 |
| --- | --- |
| 쓰기 서버를 닫음, 6회 | 1.8~1.9초 |
| 다른 서버를 엶, 6회 | 1.5~1.6초 |
| 쓰기 서버가 얼어붙음, 3회 | 3.6~3.9초 |
| 이전 쓰기 서버가 열린 채 얼어붙은 동안 다른 서버를 엶, 2회 | 7.8초 |

바뀐 상태는 다음 조회 때 드러나므로, 처음 두 시간은 조회 간격의 어디쯤에서 바뀌었는지에 따라
달라집니다. 여기에 로드 밸런서의 검사 시간이 더해집니다. 위 예시는 검사가 두 번 실패해야 서버를 뺍니다.

`test/test_serve.py`는 위의 원인을 컨테이너 없이 모두 검사합니다. HAProxy, keepalived,
systemd 설정은 실행하지 않았습니다. 이 시험에 Podman은 쓰지 않았습니다.
