"""One synthetic workflow for the isolated Woodpecker agent integration VM."""
import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import grpc
import woodpecker_pb2 as pb
import woodpecker_pb2_grpc as rpc


def stage(name, script, *, plugin=False):
    return {"steps": [{
        "name": name, "uuid": name, "type": "plugin", "on_success": True,
        "image": Path(sys.argv[2 if plugin else 1]).read_text().strip(),
        "workspace_base": "/woodpecker", "working_dir": "/woodpecker/src",
        "volumes": ["workspace:/woodpecker"],
        "environment": {"CI_REPO": "test/fixture", "CI_PIPELINE_NUMBER": "1"},
        "entrypoint": ["/bin/sh" if plugin else "/bin/bash", "-ec", script],
        "backend_options": {"kubernetes": {
            "runtimeClassName": "runsc", "serviceAccountName": "woodpecker-build-step",
            "securityContext": {
                "runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000, "fsGroup": 1000,
                "seccompProfile": {"type": "RuntimeDefault"},
                "allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]},
            },
        }},
    }]}


class Fixture(rpc.WoodpeckerServicer, rpc.WoodpeckerAuthServicer):
    sent = False

    def Auth(self, request, context):
        return pb.AuthResponse(agent_id=1, access_token="test-only")

    def Version(self, request, context):
        return pb.VersionResponse(grpc_version=16, server_version=sys.argv[3])

    def RegisterAgent(self, request, context):
        print("Registered", request.info)
        assert request.info.backend == "kubernetes" and request.info.capacity == 1
        return pb.RegisterAgentResponse(agent_id=1)

    def Next(self, request, context):
        while self.sent or not Path("/tmp/release-workflow").exists():
            if not context.is_active():
                return pb.NextResponse()
            time.sleep(1)
        self.sent = True
        config = {"volume": "workspace", "pipeline": [
            stage("prepare", """
                test "$(id -u):$(id -g)" = 1000:1000
                test ! -e /var/run/secrets/kubernetes.io/serviceaccount/token
                test "$PWD" = /woodpecker/src
                echo ok > probe
                echo prepared
                sleep 20
            """),
            stage("plugin", """
                test -x /bin/plugin-git
                test -s /etc/ssl/certs/ca-certificates.crt
                git --version
                echo plugin-verified > plugin
            """, plugin=True),
            stage("verify", """
                test "$(cat plugin)" = plugin-verified
                test "$(cat probe)" = ok
                rm plugin probe
                echo workspace-verified
            """),
        ]}
        return pb.NextResponse(workflow=pb.Workflow(
            id="1", timeout=5, payload=json.dumps(config).encode()))

    def Log(self, request, context):
        for entry in request.logEntries:
            print(entry.step_uuid, entry.data)
        return pb.Empty()

    def Update(self, request, context):
        print("Step", request.state)
        return pb.Empty()

    def Done(self, request, context):
        print("Done", request.state)
        failed = request.state.error or request.state.canceled
        Path("/tmp/workflow-result").write_text("failed" if failed else "success")
        return pb.Empty()

    def Wait(self, request, context):
        return pb.WaitResponse(canceled=False)

    def Init(self, request, context):
        return pb.Empty()

    ReportHealth = Extend = UnregisterAgent = Init


server = grpc.server(ThreadPoolExecutor(max_workers=6))
fixture = Fixture()
rpc.add_WoodpeckerAuthServicer_to_server(fixture, server)
rpc.add_WoodpeckerServicer_to_server(fixture, server)
server.add_insecure_port("192.0.2.1:9000")
server.start()
server.wait_for_termination()
