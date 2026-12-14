# Laboratorio local de AWS con Floci

Prácticas avanzadas de infraestructura y plataforma sin usar una cuenta AWS. El laboratorio se ejecuta desde Ubuntu en WSL y usa AWS CLI, Terraform, Kubernetes, Argo CD, Ansible, Keycloak, OPA, Prometheus, Grafana y Loki.

## Arquitectura

![Arquitectura del laboratorio — Archify](docs/floci-architecture-archify.svg)

Diagrama estático exportado desde Archify. La imagen compartida por la API y el worker se publica en Harbor; ambos workloads tienen varias réplicas configuradas. En Floci, EKS usa un solo nodo k3s: se practica la continuidad de pods y los límites de PDB, no la tolerancia a la pérdida de un nodo.

Cada control tiene un propósito distinto: Keycloak asigna roles de usuario para la API; IAM autoriza llamadas AWS; Kubernetes RBAC limita operaciones en el clúster; Gatekeeper valida recursos al admitirlos. CloudTrail guarda eventos de API AWS emulados. Loki recoge logs y Prometheus métricas.

## Ruta de prácticas

1. IAM y auditoría de llamadas AWS con CloudTrail.
2. EKS local y permisos de Kubernetes con RBAC.
3. Políticas de admisión con OPA Gatekeeper.
4. EC2 emulada y configuración de Linux con Ansible; VM real opcional.
5. Métricas y logs con Prometheus, Grafana, Alloy y Loki.
6. Despliegues GitOps con Argo CD.
7. Pedidos en Go con Harbor, Keycloak, roles IAM y disponibilidad de pods.
8. Instalación opcional de Harbor en una VM con Ansible.

Cada práctica incluye su diagrama y su fuente PlantUML. Ejecuta las prácticas en orden: las posteriores pueden necesitar EKS, namespaces o Argo CD de las anteriores.

## Estado de la integración

En este equipo se instaló Harbor en WSL y se creó el proyecto público `orders`. Se comprobó que el proxy de Harbor se conecta a la red de Floci y que el registro concede un token anónimo de lectura para ese proyecto. Antes de publicar la imagen, crea la cuenta robot descrita en la práctica 7.

Se validaron la configuración de Terraform, los manifiestos y los scripts. Queda pendiente comprobar el ciclo completo de publicación de imagen, despliegue y disponibilidad con el clúster activo. Las réplicas y los PDB no proporcionan tolerancia a la caída del único nodo; Keycloak y Harbor también tienen una sola instancia.

## Requisitos comprobados

- Ubuntu 24.04 en WSL, Docker Engine y Compose, `kubectl`, Helm, Ansible y Kind.
- Floci y el resto de servicios usan la red propia de Compose. No administran ni detienen otros contenedores Docker.
- EKS real de Floci crea contenedores privilegiados mediante el socket de Docker. El puerto 4566 se limita a loopback.
- Terraform 1.17.3 y AWS CLI v2 en WSL. La imagen fijada de Go compila la aplicación con Docker.

## Inicio y parada

Desde Ubuntu WSL, en esta carpeta:

```sh
source scripts/lab-env.sh
aws --version
terraform version
docker compose up -d
aws --endpoint-url "$AWS_ENDPOINT_URL" sts get-caller-identity
terraform -chdir=infra init
terraform -chdir=infra plan
terraform -chdir=infra apply
```

El primer arranque puede tardar mientras Docker descarga la imagen. Repite la llamada STS cuando Floci esté listo. Debe devolver la cuenta `000000000000`. Los perfiles de AWS se excluyen en esta sesión de Bash. Los endpoints de Terraform también apuntan al emulador.

### Práctica 1: IAM y auditoría

![Diagrama de la práctica: IAM y auditoría](docs/labs/lab-01-iam-auditoria.svg)

[Fuente PlantUML](docs/labs/lab-01-iam-auditoria.puml).

```sh
bash scripts/audit.sh
```

El script crea un objeto de prueba y obtiene una clave temporal para el usuario IAM del ejercicio. Comprueba que ese usuario pueda leer el objeto y que se le deniegue borrarlo. Luego busca los dos eventos de esa misma identidad en los JSON comprimidos que CloudTrail guarda en S3. La salida debe mostrar `GetObject OK` y `DeleteObject AccessDenied` con fecha e identidad. La clave se elimina al terminar. Consulta la [cobertura de auditoría de Floci](https://github.com/floci-io/floci/blob/2.6.0/docs/services/cloudtrail.md).

### Práctica 2: EKS y RBAC

![Diagrama de la práctica: EKS y RBAC](docs/labs/lab-02-eks-rbac.svg)

[Fuente PlantUML](docs/labs/lab-02-eks-rbac.puml).

```sh
terraform -chdir=infra apply -var=enable_eks=true
source scripts/kube-env.sh
kubectl get nodes
kubectl apply -f k8s/rbac.yaml
kubectl auth can-i list pods -n orders --as=system:serviceaccount:orders:observer
kubectl auth can-i get secrets -n orders --as=system:serviceaccount:orders:observer
```

El resultado esperado es `yes` para listar pods y `no` para leer secretos. La clave IAM de acceso y el kubeconfig quedan bajo `~/.local/state/floci-aws-labs` en WSL. La clave de bootstrap para `kubectl` es administrativa dentro de k3s por el comportamiento de [EKS en Floci](https://github.com/floci-io/floci/blob/2.6.0/docs/services/eks.md). Los límites de la cuenta de servicio se comprueban con RBAC.

Floci crea un solo nodo k3s por clúster aunque registres un managed node group. El node group de esta práctica prepara además el acceso HTTP de containerd al proxy de Harbor. Las réplicas de los pods no simulan fallos de nodo ni de host.

El clúster se crea con auditoría del plano de control. En otra terminal, ejecuta `source scripts/lab-env.sh` y `aws --endpoint-url "$AWS_ENDPOINT_URL" logs tail /aws/eks/floci-lab/cluster --since 5m` para consultar el sujeto, el verbo y el recurso de las solicitudes que registra el servidor de Kubernetes.

Para apagar solo EKS y conservar los demás recursos, ejecuta `source scripts/lab-env.sh` seguido de `terraform -chdir=infra apply -var=enable_eks=false`. Si vuelves a aprovisionar el laboratorio después de eliminar el usuario IAM o perder el estado de Floci, elimina el archivo local `~/.local/state/floci-aws-labs/eks-key` antes de volver a cargar el kubeconfig.

### Práctica 3: OPA Gatekeeper

![Diagrama de la práctica: OPA Gatekeeper](docs/labs/lab-03-opa-gatekeeper.svg)

[Fuente PlantUML](docs/labs/lab-03-opa-gatekeeper.puml).

Con EKS y el namespace `orders` activos:

```sh
helm upgrade --install gatekeeper gatekeeper \
  --repo https://open-policy-agent.github.io/gatekeeper/charts \
  --version 3.23.1 --namespace gatekeeper-system --create-namespace \
  --set replicas=1 --wait --timeout 15m
kubectl apply -f k8s/policy-template.yaml
kubectl wait --for=condition=Established crd/labpodbaselines.constraints.gatekeeper.sh --timeout=90s
kubectl apply -f k8s/policy.yaml
kubectl apply --dry-run=server -f k8s/example-pod.yaml
sed 's/privileged: false/privileged: true/' k8s/example-pod.yaml |
  kubectl apply --dry-run=server -f -
```

El primer dry run debe ser aceptado y el segundo debe ser denegado por Gatekeeper. La política solo cubre pods en `orders`. Consulta la [instalación oficial de Gatekeeper](https://open-policy-agent.github.io/gatekeeper/website/docs/install/).

### Práctica 4: EC2 y Ansible

![Diagrama de la práctica: EC2 y Ansible](docs/labs/lab-04-ec2-ansible.svg)

[Fuente PlantUML](docs/labs/lab-04-ec2-ansible.puml).

Usa una clave exclusiva del laboratorio. En el plan conserva las opciones de Terraform que ya estés usando, incluida `-var=enable_eks=true` si EKS está activo.

```sh
mkdir -p ~/.local/state/floci-aws-labs
ssh-keygen -t ed25519 -f ~/.local/state/floci-aws-labs/ec2 -N ''
source scripts/lab-env.sh
export TF_VAR_ec2_public_key="$(cat ~/.local/state/floci-aws-labs/ec2.pub)"
terraform -chdir=infra apply
terraform -chdir=infra output -raw ec2_instance_id
docker ps --format '{{.Names}} {{.Ports}}'
```

Identifica en la salida el contenedor de esa instancia y su puerto SSH publicado (rango 2200–2299). Sustituye `PUERTO` por ese valor y ejecuta el playbook dos veces:

```sh
ansible-playbook -i '127.0.0.1,' -u root \
  --private-key ~/.local/state/floci-aws-labs/ec2 \
  -e 'ansible_port=PUERTO ansible_become=false' ansible/site.yaml
```

Comprueba la huella SSH del contenedor al conectarte por primera vez. La segunda ejecución debe mostrar `changed=0`. El mismo playbook funciona en una VM Ubuntu con el usuario `ubuntu`, elevación por sudo y el puerto 22. Multipass queda sujeto a resolver el error de descarga de la imagen. Detalles en [EC2 de Floci](https://github.com/floci-io/floci/blob/2.6.0/docs/services/ec2.md).

Para el ejercicio opcional con VM real, desde WSL genera el archivo cloud-init a partir de tu clave pública del laboratorio:

```sh
vm_config="$(mktemp)"
printf '#cloud-config\nssh_authorized_keys:\n  - %s\n' \
  "$(cat ~/.local/state/floci-aws-labs/ec2.pub)" > "$vm_config"
multipass launch 24.04 --name floci-lab-vm --cpus 2 --memory 2G --disk 10G --cloud-init "$vm_config"
rm -f -- "$vm_config"
multipass info floci-lab-vm
```

Ejecuta dos veces `ansible-playbook -i 'IP_DE_LA_VM,' -u ubuntu --private-key ~/.local/state/floci-aws-labs/ec2 ansible/site.yaml`. Usa `multipass stop floci-lab-vm` al terminar para liberar la RAM de la VM.

### Práctica 5: métricas y logs de Kubernetes

![Diagrama de la práctica: métricas y logs](docs/labs/lab-05-telemetria.svg)

[Fuente PlantUML](docs/labs/lab-05-telemetria.puml).

Con EKS activo, instala el stack solo cuando llegues a esta práctica:

```sh
helm upgrade --install prometheus oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack \
  --version 85.3.0 \
  -n observability --create-namespace -f observability/prometheus.yaml
helm upgrade --install loki loki \
  --repo https://grafana.github.io/helm-charts --version 6.55.0 \
  -n observability -f observability/loki.yaml
helm upgrade --install alloy alloy \
  --repo https://grafana.github.io/helm-charts --version 1.5.2 \
  -n observability -f observability/alloy.yaml
kubectl -n observability get pods
kubectl -n observability port-forward svc/prometheus-grafana 3000:80
```

Abre Grafana en `http://localhost:3000`. El usuario inicial es `admin`. Consulta la contraseña local con `kubectl -n observability get secret prometheus-grafana -o jsonpath='{.data.admin-password}' | base64 -d`. En Explore, consulta `up` en Prometheus y `{namespace="orders"}` en Loki. Alloy solo recoge logs de pods de ese namespace. Para emitir un log de ejemplo aplica `k8s/example-pod.yaml` después de cambiar el comando de `["true"]` a `["echo", "floci-lab: telemetría de prueba"]`. Los logs de Loki son efímeros y los eventos de CloudTrail quedan en su bucket de auditoría.

Para quitar la carga de esta práctica, usa `helm uninstall alloy loki prometheus -n observability`.

### Práctica 6: sincronización con Argo CD

![Diagrama de la práctica: Argo CD y GitOps](docs/labs/lab-06-argocd-gitops.svg)

[Fuente PlantUML](docs/labs/lab-06-argocd-gitops.puml).

Con el namespace `orders` creado y los manifiestos publicados en el repositorio:

```sh
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.6/manifests/install.yaml
kubectl -n argocd rollout status deployment/argocd-server --timeout=15m
kubectl apply -f gitops/application.yaml
kubectl -n argocd get applications
kubectl -n orders rollout status deployment/orders-demo --timeout=5m
```

Prueba la reconciliación con `kubectl -n orders scale deployment/orders-demo --replicas=2`. Argo CD debe volver a una réplica. Después cambia `replicas` a 2 en `gitops/orders/deployment.yaml`, confirma y publica ese cambio en `main` y observa que el clúster converge a dos réplicas. Revierte el commit de la práctica para volver a una réplica. Para acceder a Argo CD desde el equipo, usa `kubectl -n argocd port-forward svc/argocd-server 8443:443`. Consulta la [guía oficial de Argo CD](https://argo-cd.readthedocs.io/en/stable/getting_started/).

Para parar el laboratorio conservando su estado:

```sh
docker compose down
```

No agregues `--volumes` al comando de parada si quieres conservar los recursos Floci.

### Práctica 7: pedidos en Go, Keycloak, IRSA y disponibilidad de pods

![Diagrama de la práctica: Harbor, Keycloak, IRSA y disponibilidad de pods](docs/labs/lab-07-go-keycloak-irsa.svg)

[Fuente PlantUML](docs/labs/lab-07-go-keycloak-irsa.puml).

El proyecto `orders` ya está creado como público para permitir pulls anónimos desde Kubernetes. En Harbor, crea dentro del proyecto una cuenta robot con permisos de lectura y publicación del repositorio. Desde WSL, inicia sesión con el usuario robot:

```sh
docker login localhost:5000 --username 'ROBOT_USER'
```

Sustituye `ROBOT_USER` por el nombre exacto que muestra Harbor e introduce su secreto cuando Docker lo solicite. Con EKS activo, Argo CD instalado y los manifiestos publicados en `main`, ejecuta `bash scripts/orders-up.sh`. El script conecta el proxy nginx de Harbor a la red local de Floci, construye y publica la imagen, configura los endpoints de los pods y registra las aplicaciones en Argo CD. Terraform configura containerd para resolver `harbor.local:5000` al proxy interno de Harbor por HTTP. Terraform otorga a la API acceso para enviar a SQS y leer de S3. El procesador usa su propio rol para recibir y confirmar mensajes y escribir resultados. Cada cuenta de servicio intercambia su token proyectado por credenciales temporales de STS.

Al terminar la publicación, borra la sesión de Docker con `docker logout localhost:5000`; los pods descargan del proyecto público sin esa sesión.

La API mantiene 3 réplicas y el worker 2; sus PDB permiten perder voluntariamente una réplica mientras quedan al menos 2 APIs y 1 worker. La distribución por hostname usa `ScheduleAnyway`, así que Floci puede ejecutar todos los pods en su único nodo. Keycloak de desarrollo y Harbor también siguen siendo servicios únicos: esta práctica no representa alta disponibilidad de toda la plataforma ni de los nodos.

El proyecto Harbor recibe las publicaciones autenticadas desde Docker en `localhost:5000`; el proyecto público permite que containerd descargue `harbor.local:5000/orders/floci-lab-orders:v1` sin un secreto de pull. ECR sigue disponible como recurso separado para otros ejercicios, pero estos workloads ya no lo usan.

Abre estos túneles en dos terminales WSL con `source scripts/kube-env.sh`:

```sh
kubectl -n identity port-forward svc/keycloak 18080:8080
kubectl -n orders port-forward svc/orders-api 18081:8080
```

Entra en `http://localhost:18080/admin` con `lab-admin`. Obtén la contraseña con `kubectl -n identity get secret keycloak-admin -o jsonpath='{.data.password}' | base64 -d`. En el realm `floci-lab`, crea dos usuarios con contraseñas de práctica y asigna uno al grupo `admin` y el otro a `lector`. Esta instancia de Keycloak usa almacenamiento de desarrollo efímero.

Inicia sesión con cada usuario siguiendo la URL impresa por el cliente PKCE:

```sh
admin_token="$(python3 scripts/login.py)"
reader_token="$(python3 scripts/login.py)"
curl -fsS http://127.0.0.1:18081/orders \
  -H "Authorization: Bearer $admin_token" -H 'Content-Type: application/json' \
  -d '{"item":"cafe"}'
```

El POST con el token de administrador debe devolver HTTP 202 y un ID. Consulta `GET /orders/ID` con el token lector y espera un HTTP 200 cuando el worker haya escrito el resultado. Antes del procesamiento puede devolver HTTP 404. Repite el POST con el token lector para obtener HTTP 403 y sin token para obtener HTTP 401. En Loki, busca `{namespace="orders"} | json` y correlaciona el pedido mediante `order_id`. Sigue las decisiones de autorización por `subject`, `action` y `decision`. Los tokens se mantienen en la sesión de Bash.

Si instalaste la práctica de telemetría, aplica `kubectl apply -f observability/orders-monitor.yaml`. En Grafana, usa:

| Qué observar | PromQL |
| --- | --- |
| Disponibilidad del objetivo | `up{namespace="orders",service="orders-api"}` |
| Solicitudes por método y código | `sum by (method, code) (rate(orders_http_request_duration_seconds_count[5m]))` |
| Latencia del percentil 95 | `histogram_quantile(0.95, sum by (le) (rate(orders_http_request_duration_seconds_bucket[5m])))` |

## Límites que forman parte del aprendizaje

EC2 de Floci son contenedores Linux, no máquinas virtuales completas; EKS ejecuta un único nodo k3s y sus credenciales IAM difieren de las de AWS administrado. Las réplicas y PDB de la práctica 7 protegen solo ante algunas interrupciones voluntarias de pods, no ante fallos del nodo único. Gatekeeper decide admisión de objetos Kubernetes, no autoriza llamadas AWS ni sustituye IAM. Los registros de CloudTrail y la telemetría son locales y no equivalen a servicios gestionados ni a retención inmutable de AWS.

## Seguridad y limpieza

Usa únicamente credenciales ficticias en Floci. El proyecto Harbor `orders` es público para pulls dentro de la red local; no incluyas secretos en sus imágenes. Usa una cuenta robot limitada al proyecto para publicar. No publiques archivos `.env`, claves, estados de Terraform ni kubeconfigs. El socket de Docker permite a Floci crear y administrar contenedores del daemon; por eso ejecuta solo imágenes confiables y mantén el puerto de la API en `127.0.0.1`. `terraform destroy` debe ejecutarse desde los directorios del laboratorio y revisando antes el plan.

## Publicación

Repositorio: https://github.com/gamurigm/floci-aws-labs

### Práctica opcional: Harbor administrado con Ansible

![Diagrama de la práctica: Harbor y Ansible](docs/labs/lab-08-harbor-ansible.svg)

[Fuente PlantUML](docs/labs/lab-08-harbor-ansible.puml).

Harbor ya está instalado localmente con Docker Compose en WSL y escucha solo en `http://localhost:5000`. La instalación usa Harbor 2.15.5 y almacena sus datos en `~/.local/share/floci-harbor/data`. El acceso de `admin` está guardado en `~/.local/state/floci-aws-labs/harbor-credentials.txt`, con permisos restringidos. El proyecto `orders` ya está creado como público para permitir pulls anónimos desde k3s. Docker publica con `localhost:5000`; containerd resuelve `harbor.local:5000` hacia nginx por HTTP dentro de la red Docker compartida. Para detener Harbor sin borrar sus datos, ejecuta `sudo docker compose down` desde `~/.local/share/floci-harbor/harbor`.

El resto de esta práctica enseña a automatizar una instalación separada con Ansible en una VM optativa:

Harbor se instala en una VM Ubuntu separada para no cargar el clúster del laboratorio. Requiere 2 CPU, 4 GB de RAM y 40 GB de disco; al ser un registro de imágenes, puede ocupar varios GB y descargar imágenes de contenedores. Crea la VM solo cuando tengas memoria disponible:

```sh
multipass launch 24.04 --name floci-harbor --cpus 2 --memory 4G --disk 40G
multipass info floci-harbor
```

Con la IP de la VM, ejecuta desde WSL. Ansible pedirá dos contraseñas ocultas: una para el administrador y otra para la base de datos. El playbook instala Docker, descarga Harbor 2.15.5, configura el host y arranca los servicios. Las ejecuciones siguientes mantienen la configuración y no reinstalan Harbor.

```sh
ansible-playbook -i 'IP_DE_LA_VM,' -u ubuntu \
  --private-key ~/.local/state/floci-aws-labs/ec2 \
  -e harbor_hostname=IP_DE_LA_VM ansible/harbor.yaml
```

Abre `http://IP_DE_LA_VM` desde WSL o el navegador del equipo y entra como `admin` usando la contraseña que escribiste. La instalación de práctica usa HTTP dentro de la red local y es independiente del Harbor integrado en WSL. Detén la VM al terminar para liberar memoria:

```sh
multipass stop floci-harbor
```
