# Troubleshooting

Notes from building and deploying this Python app with Docker, kind, Kubernetes, Helm, and GitHub.

## Docker image and Python startup

### Requirements install path

- If `pip install` cannot find `requirements.txt`, make the path used by `COPY` match the path passed to `pip`. In this Dockerfile, `COPY requirements.txt .` places the file at `/requirements.txt`.

### Python startup command

- If container output shows shell errors such as `from: not found`, the Python file is being executed as a shell script. Start it with Python, for example:

  ```dockerfile
  CMD ["python", "/src/app.py"]
  ```

- Rebuild the image after changing the Dockerfile:

  ```bash
  docker build -t python-app:v1 .
  ```

## kind Ingress for the course

The course uses the older kind port-mapping approach. Follow its matching [historical kind Ingress guide](https://github.com/kubernetes-sigs/kind/blob/2a022a82dfc0fae528558213a33ee465bda08044/site/content/docs/user/ingress.md#create-cluster), not the newer Cloud Provider KIND instructions.

- Set `extraPortMappings` and the `ingress-ready=true` node label when creating the kind cluster. Port mappings cannot be added to an already-created cluster.
- Install the Ingress controller used by the course and wait for its controller Pod to become ready. An Ingress resource by itself does not route traffic.

### Hostname resolution

- If the Ingress host is `python-app.test.com`, add this entry to the Windows hosts file as administrator:

  ```text
  127.0.0.1 python-app.test.com
  ```

  The file is `C:\Windows\System32\drivers\etc\hosts` and has no `.txt` extension. Test the app at `http://python-app.test.com/api/v1/healthz`.

## Kubernetes namespace and missing Pods

### Namespace-scoped commands

- Use the namespace in commands. Omitting `-n python` checks the `default` namespace:

  ```bash
  kubectl get deployments,replicasets,pods,services -n python
  kubectl describe deployment python-app -n python
  ```

- A Helm release can report `deployed` while its Deployment still cannot create Pods. Check the ReplicaSet events for the actual `FailedCreate` reason:

  ```bash
  kubectl describe rs <replicaset-name> -n python
  kubectl get events -n python --sort-by=.lastTimestamp
  ```

### ServiceAccount and Pod creation

- This chart uses the built-in `default` ServiceAccount. Its `values.yaml` sets `serviceAccount.create: false`; if a Deployment names a custom ServiceAccount, the chart must also create that account.

### Health probes

- The Flask app's health endpoint is `/api/v1/healthz`. The liveness and readiness probes must use that path; probing `/` returns 404 and can cause restarts.

## Helm install and upgrade

### Values YAML errors

- If Helm reports a YAML parse error in `values.yaml`, inspect the named line for misplaced text or a missing parent key. The service settings must be nested under `service`:

  ```yaml
  service:
    type: ClusterIP
    port: 5000
  ```

  Validate the chart before syncing or upgrading:

  ```bash
  helm lint .
  helm template python-app . --namespace python
  ```

- Keep top-level values keys unique. Duplicate `service:` blocks caused the later block to override the earlier `port`, so Helm rendered blank Service and container ports. Keep one `service` block with both `type` and `port`.

### Install versus upgrade

- Install a release for the first time:

  ```bash
  helm install python-app . -n python --create-namespace
  ```

- Apply changes to an existing release (including edits to `values.yaml` or templates):

  ```bash
  helm upgrade python-app . -n python
  kubectl rollout status deployment/python-app -n python
  kubectl get pods -n python
  ```

### Missing resources

- Useful checks if resources are missing:

  ```bash
  helm status python-app -n python
  helm get manifest python-app -n python
  ```

### Application Control blocks Helm

- If Windows Application Control blocks `helm.exe`, the executable may be present but prohibited from running. Use an administrator-approved installation or policy; do not try to bypass the control.

## Actions Runner Controller (ARC)

### Controller Pod stuck in `ContainerCreating`

- Inspect the Pod events and required Secrets:

  ```bash
  kubectl describe pod <controller-pod> -n actions-runner-system
  kubectl get secrets,certificates -n actions-runner-system
  ```

- `FailedMount` for the `controller-manager` Secret means the controller's GitHub authentication Secret is missing. For the legacy repository-level setup, create a GitHub PAT classic with the `repo` scope and enter it without echoing it or saving it in the repository. In Git Bash:

  ```bash
  read -s -p "GitHub PAT: " GITHUB_TOKEN
  echo
  kubectl create secret generic controller-manager \
    -n actions-runner-system \
    --from-literal=github_token="$GITHUB_TOKEN"
  unset GITHUB_TOKEN
  ```

- If `webhook-server-cert` is missing, check the `serving-cert` Certificate and cert-manager events. Wait for cert-manager to issue the certificate and create its target Secret. An empty Issuer DN `BadConfig` warning is not by itself a failure if the certificate is subsequently issued.

- Verify the Secret mounts have recovered and both controller containers are ready:

  ```bash
  kubectl get pods -n actions-runner-system
  kubectl get events -n actions-runner-system --sort-by=.lastTimestamp
  ```

  In this setup, creating the missing `controller-manager` Secret and allowing the webhook certificate Secret to become available resolved the mount failures; the controller Pod reached `2/2 Running`.

### Legacy RunnerDeployment webhook panic during scale-set migration

- The legacy `RunnerDeployment` objects were accepted, but creation of their Pods failed with a nil-pointer panic in `PodRunnerTokenInjector.Handle` (`pod_runner_token_injector.go:37`). This is an ARC webhook/controller failure, not a defect in the repository field in `runnerdeployment.yaml`.
- During migration to runner scale sets, check for leftover legacy resources:

  ```bash
  kubectl get runnerdeployments,runners -A
  ```

- The old `mutating-webhook-configuration` included `mutate-runner-pod.webhook.actions.summerwind.dev`, which intercepted Pod creates and returned a denial after the panic. Its `failurePolicy: Ignore` did not override the webhook's explicit denial. After confirming legacy RunnerDeployment resources are no longer in use, remove only that legacy mutating configuration:

  ```bash
  kubectl delete mutatingwebhookconfiguration mutating-webhook-configuration
  ```

  Do not remove it while the cluster still depends on legacy RunnerDeployment resources.

### Scale-set Helm release deployed but no runner Pods

- The `gha-runner-scale-set` chart creates the `AutoscalingRunnerSet`; it does not install the controller that reconciles it. Install both charts at matching versions. In this setup both charts use `0.15.1`:

  ```bash
  helm upgrade --install arc \
    oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller \
    --version 0.15.1 \
    --namespace arc-system \
    --create-namespace
  ```

- The runner-set release must reference the controller's actual ServiceAccount. With Helm release `arc`, namespace `arc-system`, the ServiceAccount is `arc-gha-rs-controller`. The runner chart release is in `arc-runners`.
- `helm status` showing `deployed` confirms only that Helm installed the release. Verify controller rollout, scale-set status, Pod events, and logs:

  ```bash
  kubectl rollout status deployment/arc-gha-rs-controller -n arc-system
  kubectl get autoscalingrunnersets,pods -n arc-runners
  kubectl get events -n arc-runners --sort-by=.lastTimestamp
  kubectl logs deployment/arc-gha-rs-controller -n arc-system --tail=100
  ```

- In this setup the controller initially could not start because the legacy mutating webhook denied its Pod. Removing the old legacy mutating configuration allowed the scale-set controller to roll out. It created the GitHub scale set and an `EphemeralRunnerSet`. The runner Pod is now `1/1 Running`; its `EphemeralRunner` has `RunnerID 2` and phase `Pending`, which is the expected waiting-for-a-job (idle) state. The repository's GitHub UI status has not been separately checked.

## Argo CD

### Invalid chart spec or stale Git revision

- For `InvalidSpecError` or `helm template` errors, validate the chart locally with `helm lint charts/python-app` and `helm template python-app charts/python-app --namespace python`.
- Argo CD renders the chart from the configured Git revision, not uncommitted local files. If local rendering succeeds but Argo CD still reports an old `values.yaml` error, commit and push the fix to the branch configured in the Application, then refresh or retry the Application.

## GitHub push permissions and multiple accounts

### Commit identity versus authentication

- `git config user.name` and `git config user.email` set commit attribution only. They do not select the GitHub account used to authenticate or grant repository access.
- A 403 over an HTTPS remote can mean Git is using a cached GitHub account without write access. For multiple accounts, SSH host aliases let each repository select a key without repeatedly replacing credentials.

### SSH account selection

- This repository's SSH alias is `github-aravind`, using `~/.ssh/id_ed25519_aravinddevopsAI`. The matching public key must be registered with the intended GitHub account.
- Test which account/key SSH uses:

  ```bash
  ssh -T git@github-aravind
  ```

  GitHub's message that it does not provide shell access is expected. A greeting containing `owner/repository` indicates a repository deploy key; it needs write access enabled to push.

### Remote and write access

- Ensure the repository remote uses SSH, not HTTPS:

  ```bash
  git remote set-url origin git@github-aravind:aravinddevopsAI/python-app.git
  git remote -v
  git push -u origin main
  ```

- The authenticated account still needs write permission on the repository. Never share or commit the private key (the file without `.pub`).
