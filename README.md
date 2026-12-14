# Laboratorio local de AWS con Floci

Prácticas avanzadas de infraestructura y plataforma sin usar una cuenta AWS. El laboratorio se ejecuta desde Ubuntu en WSL y usa AWS CLI, Terraform, Kubernetes, Argo CD, Ansible, Keycloak, OPA, Prometheus, Grafana y Loki.

## Arquitectura

```mermaid
flowchart LR
  User[Usuario] --> KC[Keycloak OIDC]
  User --> API[API de pedidos Go]
  API --> SQS[Floci SQS]
  Worker[Procesador Go] --> SQS
  Worker --> S3[Floci S3]
  TF[Terraform] --> Floci[Floci AWS :4566]
  Floci --> EKS[EKS local respaldado por k3s]
  Argo[Argo CD] --> EKS
  Prom[Prometheus] --> EKS
  Loki[Loki] --> EKS
  Grafana[Grafana] --> Prom
  Grafana --> Loki
  CloudTrail[Floci CloudTrail] --> S3
  OPA[OPA Gatekeeper] --> EKS
```

Cada control tiene un propósito distinto: Keycloak asigna roles de usuario para la API; IAM autoriza llamadas AWS; Kubernetes RBAC limita operaciones en el clúster; Gatekeeper valida recursos al admitirlos. CloudTrail guarda eventos de API AWS emulados. Loki recoge logs y Prometheus métricas.

## Requisitos comprobados

- Ubuntu 24.04 en WSL, Docker Engine y Compose, `kubectl`, Helm, Ansible y Kind.
- Floci y el resto de servicios usan la red propia de Compose. No administran ni detienen otros contenedores Docker.
- EKS real de Floci crea contenedores privilegiados mediante el socket de Docker. El puerto 4566 se limita a loopback.
- Terraform y AWS CLI todavía deben instalarse en WSL; no se encontró `go` en WSL, así que Go se compilará mediante contenedores.

## Inicio y parada

Desde Ubuntu WSL, en esta carpeta:

```sh
docker compose up -d
docker compose logs -f floci
```

Para parar el laboratorio conservando su estado:

```sh
docker compose down
```

No agregues `--volumes` al comando de parada si quieres conservar los recursos Floci.

## Ruta de prácticas

1. **Floci e IAM:** configurar AWS CLI con endpoint local y credenciales de laboratorio; crear identidades, roles y políticas; activar IAM Enforcement y verificar una llamada permitida y otra denegada.
2. **Terraform y AWS local:** aprovisionar VPC, subredes, EC2, EKS, ECR, S3, SQS, CloudTrail y roles. Ejecutar `terraform plan`, `apply` y `destroy` con una región y cuenta de laboratorio.
3. **EKS y RBAC:** crear el clúster k3s de Floci, generar un kubeconfig independiente, configurar namespaces, service accounts y RoleBindings; comprobar acceso permitido y `Forbidden`.
4. **Microservicios Go:** API `POST /orders` y `GET /orders/{id}`, más procesador asíncrono SQS→S3. La API valida JWT de Keycloak (`iss`, `aud`, firma, expiración y rol): `admin` crea pedidos y `lector` consulta. IRSA limita al procesador a las operaciones necesarias de SQS y S3.
5. **GitOps con Argo CD:** desplegar la aplicación desde este repositorio público y practicar reconciliación de cambios en Git frente a modificaciones manuales. El acceso de administración a Argo CD permanece local.
6. **Políticas OPA:** instalar Gatekeeper y probar políticas para exigir límites de recursos, imágenes permitidas, etiquetas obligatorias y prohibir contenedores privilegiados en namespaces de aplicaciones. Documentar excepciones acotadas para componentes del sistema.
7. **Telemetría y logs:** instalar Prometheus/Grafana y Loki; crear dashboard de disponibilidad, latencia, tasa de errores y consumo; filtrar logs de API y worker por pedido. Guardar eventos de administración AWS de CloudTrail en el bucket del laboratorio y correlacionarlos por identidad y acción.
8. **Ansible y EC2:** lanzar instancia Linux simulada de Floci, conectarse por SSH al puerto asignado, aplicar un playbook y repetirlo para verificar idempotencia.
9. **VM real opcional:** Multipass está instalado, pero la creación de Ubuntu falló porque la imagen descargada no pasó la verificación SHA256. Reintentar tras corregir la caché/origen de imagen; esta práctica no bloquea las demás.
10. **Operación:** repetir despliegues, diagnosticar fallos, conservar el estado y destruir solo los recursos con el prefijo del laboratorio.

## Límites que forman parte del aprendizaje

EC2 de Floci son contenedores Linux, no máquinas virtuales completas; EKS usa k3s y sus credenciales IAM difieren de las de AWS administrado. Gatekeeper decide admisión de objetos Kubernetes, no autoriza llamadas AWS ni sustituye IAM. Los registros de CloudTrail y la telemetría son locales y no equivalen a servicios gestionados ni a retención inmutable de AWS.

## Seguridad y limpieza

Usa únicamente credenciales ficticias en Floci. No publiques archivos `.env`, claves, estados de Terraform ni kubeconfigs. El socket de Docker permite a Floci crear y administrar contenedores del daemon; por eso ejecuta solo imágenes confiables y mantén el puerto de la API en `127.0.0.1`. `terraform destroy` debe ejecutarse desde los directorios del laboratorio y revisando antes el plan.

## Publicación

Repositorio: https://github.com/gamurigm/floci-aws-labs
