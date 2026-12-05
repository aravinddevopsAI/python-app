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
