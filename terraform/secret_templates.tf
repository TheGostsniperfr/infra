# Reference manual vars: https://developer.hashicorp.com/terraform/language/block/variable#specification

# variable "fixme_var" {
#   description = "An example of a var"
#   type        = string
#   sensitive   = true # Specifies if terraform hides this value in CLI output
# }

# Doc: https://registry.terraform.io/providers/hashicorp/vault/latest/docs/resources/kv_secret_v2
# resource "vault_kv_secret_v2" "fixme_secret" {
#   mount               = vault_mount.kvv2.path
#   name                = "fixme/path"
#   cas                 = 1
#   delete_all_versions = true
#   data_json = jsonencode({
#     FIXME_KEY = var.fixme_var
#   })
# }


# -----------------------------------------------------------------------------
# Cloudflare Secrets
# -----------------------------------------------------------------------------

variable "cloudflare_api_token_secret_var" {
  description = "Cloudflare API token with permissions to manage DNS records."
  type        = string
  sensitive   = true
}

# -----------------------------------------------------------------------------
# Arffornia K8s Cluster Secrets
# -----------------------------------------------------------------------------

# --- Arffornia Proxy ---
variable "arffornia_forwarding_secret_var" {
  description = "Velocity forwarding secret."
  type        = string
  sensitive   = true
}
variable "arffornia_nuvotifier_token_var" {
  description = "NuVotifier token."
  type        = string
  sensitive   = true
}
variable "arffornia_nuvotifier_private_key_var" {
  description = "NuVotifier private key."
  type        = string
  sensitive   = true
}
variable "arffornia_nuvotifier_public_key_var" {
  description = "NuVotifier public key."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "arffornia_proxy_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/proxy"
  data_json = jsonencode({
    CFG_FORWARDING_SECRET      = var.arffornia_forwarding_secret_var
    CFG_NUVOTIFIER_TOKEN       = var.arffornia_nuvotifier_token_var
    CFG_NUVOTIFIER_PRIVATE_KEY = var.arffornia_nuvotifier_private_key_var
    CFG_NUVOTIFIER_PUBLIC_KEY  = var.arffornia_nuvotifier_public_key_var
  })
}

# --- Arffornia Service Accounts ---
variable "arffornia_svc_proxy_id_var" {
  description = "Service Account Client ID for the proxy."
  type        = string
  sensitive   = true
}
variable "arffornia_svc_proxy_password_var" {
  description = "Service Account Client Secret for the proxy."
  type        = string
  sensitive   = true
}
variable "arffornia_svc_id_var" {
  description = "Service Account Client ID for the Minecraft server."
  type        = string
  sensitive   = true
}
variable "arffornia_svc_password_var" {
  description = "Service Account Client Secret for the Minecraft server."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "arffornia_svc_proxy_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/svc-proxy"
  data_json = jsonencode({
    SVC_ID       = var.arffornia_svc_proxy_id_var
    SVC_PASSWORD = var.arffornia_svc_proxy_password_var
  })
}

resource "vault_kv_secret_v2" "arffornia_svc_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/svc"
  data_json = jsonencode({
    SVC_ID       = var.arffornia_svc_id_var
    SVC_PASSWORD = var.arffornia_svc_password_var
  })
}

# --- Arffornia Server ---
variable "arffornia_rcon_password_var" {
  description = "RCON password for Minecraft servers."
  type        = string
  sensitive   = true
}
variable "arffornia_discord_bot_channel_var" {
  description = "Discord bot channel ID."
  type        = string
  sensitive   = true
}
variable "arffornia_discord_bot_token_var" {
  description = "Discord bot token."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "arffornia_server_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/server"
  data_json = jsonencode({
    CFG_RCON_PASSWORD = var.arffornia_rcon_password_var
  })
}

resource "vault_kv_secret_v2" "arffornia_discord_bot_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/discord-bot"
  data_json = jsonencode({
    CFG_DISCORD_BOT_CHANNEL = var.arffornia_discord_bot_channel_var
    CFG_DISCORD_BOT_TOKEN   = var.arffornia_discord_bot_token_var
  })
}

# --- Arffornia Website ---
variable "website_app_key_var" {
  description = "Laravel application key for the website."
  type        = string
  sensitive   = true
}
variable "website_azure_oauth_client_id_var" {
  description = "Azure OAuth Client ID."
  type        = string
  sensitive   = true
}
variable "website_azure_oauth_client_secret_var" {
  description = "Azure OAuth client secret of the prod app, used only when azure_prod_app_object_id_var is empty (Terraform makes the secret otherwise)."
  type        = string
  sensitive   = true
}
variable "website_pusher_app_id_var" {
  description = "Pusher App ID."
  type        = string
  sensitive   = true
}
variable "website_pusher_app_key_var" {
  description = "Pusher App Key."
  type        = string
  sensitive   = true
}
variable "website_pusher_app_secret_var" {
  description = "Pusher App Secret."
  type        = string
  sensitive   = true
}
variable "website_reverb_app_id_var" {
  description = "Reverb App ID."
  type        = string
  sensitive   = true
}
variable "website_reverb_app_key_var" {
  description = "Reverb App Key."
  type        = string
  sensitive   = true
}
variable "website_reverb_app_secret_var" {
  description = "Reverb App Secret."
  type        = string
  sensitive   = true
}

variable "website_discord_crash_webhook_var" {
  description = "Discord webhook URL of the crash-report channel, shared by prod and staging (each message names its environment)."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "arffornia_website_secret" {
  mount = vault_mount.kvv2.path
  name  = "arffornia/website"
  data_json = jsonencode({
    APP_KEY                   = var.website_app_key_var
    AZURE_OAUTH_CLIENT_ID     = var.website_azure_oauth_client_id_var
    AZURE_OAUTH_CLIENT_SECRET = local.website_prod_client_secret
    PUSHER_APP_ID             = var.website_pusher_app_id_var
    PUSHER_APP_KEY            = var.website_pusher_app_key_var
    PUSHER_APP_SECRET         = var.website_pusher_app_secret_var
    REVERB_APP_ID             = var.website_reverb_app_id_var
    REVERB_APP_KEY            = var.website_reverb_app_key_var
    REVERB_APP_SECRET         = var.website_reverb_app_secret_var
    DISCORD_CRASH_WEBHOOK_URL = var.website_discord_crash_webhook_var
  })
}

# --- Arffornia Database ---
variable "postgres_arffornia_user_var" {
  description = "Postgres username for the Arffornia database."
  type        = string
  sensitive   = true
}
variable "postgres_arffornia_password_var" {
  description = "Postgres password for the Arffornia database."
  type        = string
  sensitive   = true
}
variable "postgres_luckperms_user_var" {
  description = "Postgres username for the Luckperms database."
  type        = string
  sensitive   = true
}
variable "postgres_luckperms_password_var" {
  description = "Postgres password for the Luckperms database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "postgres_arffornia_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/arffornia"
  data_json = jsonencode({
    username = var.postgres_arffornia_user_var
    password = var.postgres_arffornia_password_var
  })
}

resource "vault_kv_secret_v2" "postgres_luckperms_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/luckperms"
  data_json = jsonencode({
    username = var.postgres_luckperms_user_var
    password = var.postgres_luckperms_password_var
  })
}

# -----------------------------------------------------------------------------
# Adminer Secrets
# -----------------------------------------------------------------------------
variable "adminer_basic_auth_var" {
  description = "Basic auth credential for Adminer, created with `htpasswd`."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "adminer_basic_auth_secret" {
  mount = vault_mount.kvv2.path
  name  = "adminer/basic-auth"
  data_json = jsonencode({
    auth = var.adminer_basic_auth_var
  })
}

variable "adminer_envoy_auth_client_secret_var" {
  description = "OIDC client secret for Adminer Envoy auth."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "adminer_envoy_auth_secret" {
  mount = vault_mount.kvv2.path
  name  = "adminer/envoy-auth"
  data_json = jsonencode({
    client-secret = keycloak_openid_client.arffornia_openid_client.client_secret
  })
}

# -----------------------------------------------------------------------------
# CSI Driver SMB Secrets
# -----------------------------------------------------------------------------
variable "smb_nas_user_var" {
  description = "Username for SMB NAS."
  type        = string
  sensitive   = true
}
variable "smb_nas_password_var" {
  description = "Password for SMB NAS."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "smb_nas_credentials_secret" {
  mount = vault_mount.kvv2.path
  name  = "smb/nas-credentials"
  data_json = jsonencode({
    username = var.smb_nas_user_var
    password = var.smb_nas_password_var
  })
}

# -----------------------------------------------------------------------------
# Longhorn Secrets
# -----------------------------------------------------------------------------

variable "longhorn_envoy_auth_client_secret_var" {
  description = "OIDC client secret for Longhorn Envoy auth."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "longhorn_envoy_auth_secret" {
  mount = vault_mount.kvv2.path
  name  = "longhorn/envoy-auth"
  data_json = jsonencode({
    client-secret = keycloak_openid_client.arffornia_openid_client.client_secret
  })
}

# -----------------------------------------------------------------------------
# Keycloak Secrets
# -----------------------------------------------------------------------------
variable "keycloak_admin_user_var" {
  description = "Admin username for Keycloak."
  type        = string
  sensitive   = true
}
variable "keycloak_admin_password_var" {
  description = "Admin password for Keycloak."
  type        = string
  sensitive   = true
}
variable "keycloak_smtp_user_var" {
  description = "Gmail address Keycloak sends mail from (SMTP username)."
  type        = string
  sensitive   = true
}
variable "keycloak_smtp_password_var" {
  description = "Google app password of that Gmail account."
  type        = string
  sensitive   = true
}
variable "postgres_keycloak_user_var" {
  description = "Postgres username for the Keycloak database."
  type        = string
  sensitive   = true
}
variable "postgres_keycloak_password_var" {
  description = "Postgres password for the Keycloak database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "keycloak_admin_secret" {
  mount = vault_mount.kvv2.path
  name  = "keycloak/admin"
  data_json = jsonencode({
    username = var.keycloak_admin_user_var
    password = var.keycloak_admin_password_var
  })
}
resource "vault_kv_secret_v2" "postgres_keycloak_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/keycloak"
  data_json = jsonencode({
    username = var.postgres_keycloak_user_var
    password = var.postgres_keycloak_password_var
  })
}

# -----------------------------------------------------------------------------
# Garage S3 Secrets
# -----------------------------------------------------------------------------

# Postgres backup key
variable "garage_postgres_backup_access_key_var" {
  description = "Garage S3 access key for postgres backups."
  type        = string
  sensitive   = true
}
variable "garage_postgres_backup_secret_key_var" {
  description = "Garage S3 secret key for postgres backups."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "garage_postgres_backup_credentials" {
  mount = vault_mount.kvv2.path
  name  = "garage-s3/postgres-backup-key"
  data_json = jsonencode({
    AWS_ACCESS_KEY_ID     = var.garage_postgres_backup_access_key_var
    AWS_SECRET_ACCESS_KEY = var.garage_postgres_backup_secret_key_var
  })
}

# Keycloak database dumps key, bucket keycloak-backups
variable "garage_keycloak_backup_access_key_var" {
  description = "Garage S3 access key for the Keycloak database dumps."
  type        = string
  sensitive   = true
}
variable "garage_keycloak_backup_secret_key_var" {
  description = "Garage S3 secret key for the Keycloak database dumps."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "garage_keycloak_backup_credentials" {
  mount = vault_mount.kvv2.path
  name  = "garage-s3/keycloak-backup-key"
  data_json = jsonencode({
    AWS_ACCESS_KEY_ID     = var.garage_keycloak_backup_access_key_var
    AWS_SECRET_ACCESS_KEY = var.garage_keycloak_backup_secret_key_var
  })
}

# Longhorn backup key
variable "garage_longhorn_backup_access_key_var" {
  description = "Garage S3 access key for longhorn backups."
  type        = string
  sensitive   = true
}
variable "garage_longhorn_backup_secret_key_var" {
  description = "Garage S3 secret key for longhorn backups."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "garage_longhorn_backup_credentials" {
  mount = vault_mount.kvv2.path
  name  = "garage-s3/longhorn-backup-key"
  data_json = jsonencode({
    AWS_ACCESS_KEY_ID     = var.garage_longhorn_backup_access_key_var
    AWS_SECRET_ACCESS_KEY = var.garage_longhorn_backup_secret_key_var
  })
}

# User avatars key (for website)
variable "garage_user_avatars_access_key_var" {
  description = "Garage S3 access key for user avatars."
  type        = string
  sensitive   = true
}
variable "garage_user_avatars_secret_key_var" {
  description = "Garage S3 secret key for user avatars."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "garage_user_avatars_credentials" {
  mount = vault_mount.kvv2.path
  name  = "garage-s3/user-avatars-key"
  data_json = jsonencode({
    AWS_ACCESS_KEY_ID     = var.garage_user_avatars_access_key_var
    AWS_SECRET_ACCESS_KEY = var.garage_user_avatars_secret_key_var
  })
}

# -----------------------------------------------------------------------------
# Monitoring Secrets
# -----------------------------------------------------------------------------
variable "grafana_admin_user_var" {
  description = "Admin username for Grafana."
  type        = string
  sensitive   = true
}
variable "grafana_admin_password_var" {
  description = "Admin password for Grafana."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "grafana_admin_secret" {
  mount = vault_mount.kvv2.path
  name  = "grafana/admin"
  data_json = jsonencode({
    "admin-user"     = var.grafana_admin_user_var
    "admin-password" = var.grafana_admin_password_var
  })
}

# -----------------------------------------------------------------------------
# N8n Secrets
# -----------------------------------------------------------------------------
variable "n8n_encryption_key_var" {
  description = "Encryption key for n8n."
  type        = string
  sensitive   = true
}
variable "postgres_n8n_user_var" {
  description = "Postgres username for the N8n database."
  type        = string
  sensitive   = true
}
variable "postgres_n8n_password_var" {
  description = "Postgres password for the N8n database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "n8n_encryption_key_secret" {
  mount = vault_mount.kvv2.path
  name  = "n8n/encryption-key"
  data_json = jsonencode({
    key = var.n8n_encryption_key_var
  })
}
resource "vault_kv_secret_v2" "postgres_n8n_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/n8n"
  data_json = jsonencode({
    username = var.postgres_n8n_user_var
    password = var.postgres_n8n_password_var
  })
}

# -----------------------------------------------------------------------------
# Nextcloud Secrets
# -----------------------------------------------------------------------------
variable "nextcloud_admin_user_var" {
  description = "Admin username for Nextcloud."
  type        = string
  sensitive   = true
}
variable "nextcloud_admin_password_var" {
  description = "Admin password for Nextcloud."
  type        = string
  sensitive   = true
}
variable "postgres_nextcloud_user_var" {
  description = "Postgres username for the Nextcloud database."
  type        = string
  sensitive   = true
}
variable "postgres_nextcloud_password_var" {
  description = "Postgres password for the Nextcloud database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "nextcloud_admin_secret" {
  mount = vault_mount.kvv2.path
  name  = "nextcloud/admin"
  data_json = jsonencode({
    username = var.nextcloud_admin_user_var
    password = var.nextcloud_admin_password_var
  })
}
resource "vault_kv_secret_v2" "postgres_nextcloud_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/nextcloud"
  data_json = jsonencode({
    username = var.postgres_nextcloud_user_var
    password = var.postgres_nextcloud_password_var
  })
}

# -----------------------------------------------------------------------------
# Plex Secrets
# -----------------------------------------------------------------------------
variable "plex_claim_token_var" {
  description = "Plex claim token for server setup."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "plex_claim_secret" {
  mount = vault_mount.kvv2.path
  name  = "plex/claim"
  data_json = jsonencode({
    token = var.plex_claim_token_var
  })
}

# -----------------------------------------------------------------------------
# Vaultwarden Secrets
# -----------------------------------------------------------------------------
variable "vaultwarden_admin_token_var" {
  description = "Admin token for Vaultwarden."
  type        = string
  sensitive   = true
}
variable "postgres_vaultwarden_user_var" {
  description = "Postgres username for the Vaultwarden database."
  type        = string
  sensitive   = true
}
variable "postgres_vaultwarden_password_var" {
  description = "Postgres password for the Vaultwarden database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "vaultwarden_admin_secret" {
  mount = vault_mount.kvv2.path
  name  = "vaultwarden/admin"
  data_json = jsonencode({
    ADMIN_TOKEN = var.vaultwarden_admin_token_var
  })
}
resource "vault_kv_secret_v2" "postgres_vaultwarden_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/vaultwarden"
  data_json = jsonencode({
    username = var.postgres_vaultwarden_user_var
    password = var.postgres_vaultwarden_password_var
  })
}

# -----------------------------------------------------------------------------
# Cert-Manager Secrets
# -----------------------------------------------------------------------------

resource "vault_kv_secret_v2" "cert_manager_cloudflare_api_token_secret" {
  mount = vault_mount.kvv2.path
  name  = "cert-manager/cloudflare-api-token"
  data_json = jsonencode({
    api-token = var.cloudflare_api_token_secret_var
  })
}

# -----------------------------------------------------------------------------
# Logging Secrets (Loki on Garage)
# -----------------------------------------------------------------------------
variable "loki_s3_access_key_var" {
  description = "Garage access key ID of loki-key."
  type        = string
  sensitive   = true
}
variable "loki_s3_secret_key_var" {
  description = "Garage secret key of loki-key."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "logging_loki_s3_secret" {
  mount = vault_mount.kvv2.path
  name  = "logging/loki-s3"
  data_json = jsonencode({
    AWS_ACCESS_KEY_ID     = var.loki_s3_access_key_var
    AWS_SECRET_ACCESS_KEY = var.loki_s3_secret_key_var
  })
}

# -----------------------------------------------------------------------------
# Monitoring Secrets (Discord)
# -----------------------------------------------------------------------------
variable "discord_webhook_general_var" {
  description = "Discord Webhook URL for Alertmanager general alerts."
  type        = string
  sensitive   = true
}

variable "discord_webhook_critical_var" {
  description = "Discord Webhook URL for Alertmanager critical alerts."
  type        = string
  sensitive   = true
}

variable "discord_webhook_arffornia_var" {
  description = "Discord Webhook URL for Alertmanager Arffornia alerts."
  type        = string
  sensitive   = true
}

# Read-only Postgres role for the Arffornia Business dashboard. The role itself is created by
# hand with this password (k8s/config/monitoring/README.md), Terraform only owns the value.
resource "random_password" "grafana_arffornia_db" {
  length  = 32
  special = false
}

resource "vault_kv_secret_v2" "monitoring_grafana_arffornia_db_secret" {
  mount = vault_mount.kvv2.path
  name  = "monitoring/grafana-arffornia-db"
  data_json = jsonencode({
    password = random_password.grafana_arffornia_db.result
  })
}

resource "vault_kv_secret_v2" "monitoring_grafana_oidc_secret" {
  mount = vault_mount.kvv2.path
  name  = "monitoring/grafana-oidc"
  data_json = jsonencode({
    client_secret = keycloak_openid_client.grafana.client_secret
  })
}

resource "vault_kv_secret_v2" "monitoring_discord_secret" {
  mount = vault_mount.kvv2.path
  name  = "monitoring/discord"
  data_json = jsonencode({
    webhook_general   = var.discord_webhook_general_var
    webhook_critical  = var.discord_webhook_critical_var
    webhook_arffornia = var.discord_webhook_arffornia_var
  })
}

# -----------------------------------------------------------------------------
# Coder Secrets
# -----------------------------------------------------------------------------

variable "coder_github_client_id_var" {
  description = "GitHub OAuth Client ID for Coder."
  type        = string
  sensitive   = true
}
variable "coder_github_client_secret_var" {
  description = "GitHub OAuth Client Secret for Coder."
  type        = string
  sensitive   = true
}
variable "postgres_coder_user_var" {
  description = "Postgres user for Coder."
  type        = string
  sensitive   = true
}
variable "postgres_coder_password_var" {
  description = "Postgres password for Coder."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "coder_config_secret" {
  mount = vault_mount.kvv2.path
  name  = "coder/config"
  data_json = jsonencode({
    CODER_OAUTH2_GITHUB_CLIENT_ID     = var.coder_github_client_id_var
    CODER_OAUTH2_GITHUB_CLIENT_SECRET = var.coder_github_client_secret_var
  })
}

resource "vault_kv_secret_v2" "postgres_coder_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/coder"
  data_json = jsonencode({
    username = var.postgres_coder_user_var
    password = var.postgres_coder_password_var
  })
}

# -----------------------------------------------------------------------------
# Photo-AI Secrets
# -----------------------------------------------------------------------------

variable "photo_ai_discord_token_var" {
  description = "Discord bot token for the photo-ai bot."
  type        = string
  sensitive   = true
}

variable "photo_ai_runner_auth_token_var" {
  description = "Shared auth token between Discord bot and workstation runner."
  type        = string
  sensitive   = true
}

variable "postgres_photoai_user_var" {
  description = "Postgres username for the photoai database."
  type        = string
  sensitive   = true
}

variable "postgres_photoai_password_var" {
  description = "Postgres password for the photoai database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "photo_ai_discord_secret" {
  mount = vault_mount.kvv2.path
  name  = "photo-ai/discord"
  data_json = jsonencode({
    token    = var.photo_ai_discord_token_var
    guild_id = "577223034642104328"
  })
}

resource "vault_kv_secret_v2" "photo_ai_runner_secret" {
  mount = vault_mount.kvv2.path
  name  = "photo-ai/runner"
  data_json = jsonencode({
    auth_token = var.photo_ai_runner_auth_token_var
  })
}

resource "vault_kv_secret_v2" "postgres_photoai_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/photoai"
  data_json = jsonencode({
    username = var.postgres_photoai_user_var
    password = var.postgres_photoai_password_var
  })
}

# -----------------------------------------------------------------------------
# Immich Secrets
# -----------------------------------------------------------------------------

variable "immich_secret_key_var" {
  description = "Random secret key for Immich session tokens."
  type        = string
  sensitive   = true
}

variable "postgres_immich_user_var" {
  description = "Postgres username for the immich database."
  type        = string
  sensitive   = true
}

variable "postgres_immich_password_var" {
  description = "Postgres password for the immich database."
  type        = string
  sensitive   = true
}

resource "vault_kv_secret_v2" "immich_secret_key_secret" {
  mount = vault_mount.kvv2.path
  name  = "immich/secret-key"
  data_json = jsonencode({
    value = var.immich_secret_key_var
  })
}

resource "vault_kv_secret_v2" "postgres_immich_secret" {
  mount = vault_mount.kvv2.path
  name  = "postgres/immich"
  data_json = jsonencode({
    username = var.postgres_immich_user_var
    password = var.postgres_immich_password_var
  })
}

# -----------------------------------------------------------------------------
# ArgoCD Secrets
# -----------------------------------------------------------------------------
resource "vault_kv_secret_v2" "argocd_oidc_secret" {
  mount = vault_mount.kvv2.path
  name  = "argocd/oidc"

  data_json = jsonencode({
    "oidc.keycloak.clientSecret" = keycloak_openid_client.argocd.client_secret
  })
}


# -----------------------------------------------------------------------------
# GitLab Secrets
# -----------------------------------------------------------------------------
# The chart's shared-secrets job is disabled: every secret GitLab reads is generated here,
# so a rebuild from scratch (DRP) gets the exact same values back from Vault.
# Formats: https://docs.gitlab.com/charts/installation/secrets/#manual-secret-creation-optional

variable "postgres_gitlab_user_var" {
  description = "Postgres user for GitLab."
  type        = string
  sensitive   = true
}
variable "postgres_gitlab_password_var" {
  description = "Postgres password for GitLab."
  type        = string
  sensitive   = true
}
variable "gitlab_s3_access_key_var" {
  description = "Garage access key ID of gitlab-key."
  type        = string
  sensitive   = true
}
variable "gitlab_s3_secret_key_var" {
  description = "Garage secret key of gitlab-key."
  type        = string
  sensitive   = true
}
variable "gitlab_runner_token_var" {
  description = "Instance runner authentication token (glrt-...). Null until the runner is created in the GitLab UI."
  type        = string
  sensitive   = true
  default     = null
}

# Rails keys encrypt database columns (CI variables, 2FA secrets, tokens...). Without them a
# database restore is unusable, so Terraform must never recreate them.
resource "random_id" "gitlab_rails" {
  for_each    = toset(["secret_key_base", "otp_key_base", "db_key_base", "encrypted_settings_key_base"])
  byte_length = 64

  lifecycle {
    prevent_destroy = true
  }
}

resource "random_password" "gitlab_rails" {
  for_each = toset([
    "active_record_encryption_primary_key",
    "active_record_encryption_deterministic_key",
    "active_record_encryption_key_derivation_salt",
  ])
  length  = 32
  special = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "tls_private_key" "gitlab_rails_oidc" {
  algorithm = "RSA"
  rsa_bits  = 2048

  lifecycle {
    prevent_destroy = true
  }
}

# Tokens shared between GitLab components. Formats follow the chart's shared-secrets job.
resource "random_password" "gitlab" {
  for_each = {
    redis                 = 32
    root                  = 64
    shell                 = 64
    gitaly                = 64
    registry_http         = 128
    registry_notification = 32
  }
  length  = each.value
  special = false
}

resource "random_id" "gitlab" {
  for_each = {
    workhorse = 32
  }
  byte_length = each.value
}

# gitlab-shell SSH host keys
resource "tls_private_key" "gitlab_ssh_host" {
  for_each = {
    rsa     = { algorithm = "RSA", ecdsa_curve = null }
    ecdsa   = { algorithm = "ECDSA", ecdsa_curve = "P256" }
    ed25519 = { algorithm = "ED25519", ecdsa_curve = null }
  }
  algorithm   = each.value.algorithm
  rsa_bits    = each.value.algorithm == "RSA" ? 3072 : null
  ecdsa_curve = each.value.ecdsa_curve
}

# Signs the JWTs Rails issues for the container registry
resource "tls_private_key" "gitlab_registry_auth" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "gitlab_registry_auth" {
  private_key_pem       = tls_private_key.gitlab_registry_auth.private_key_pem
  validity_period_hours = 87600
  allowed_uses          = ["digital_signature"]

  subject {
    common_name = "gitlab-issuer"
  }
}

locals {
  gitlab_vault_secrets = {
    "postgres/gitlab" = {
      username = var.postgres_gitlab_user_var
      password = var.postgres_gitlab_password_var
    }
    "gitlab/s3" = {
      access_key = var.gitlab_s3_access_key_var
      secret_key = var.gitlab_s3_secret_key_var
    }
    "gitlab/oidc" = {
      client_secret = keycloak_openid_client.gitlab.client_secret
    }
    "gitlab/redis" = {
      password = random_password.gitlab["redis"].result
    }
    "gitlab/rails" = {
      "secrets.yml" = yamlencode({
        production = {
          secret_key_base                              = random_id.gitlab_rails["secret_key_base"].hex
          otp_key_base                                 = random_id.gitlab_rails["otp_key_base"].hex
          db_key_base                                  = random_id.gitlab_rails["db_key_base"].hex
          encrypted_settings_key_base                  = random_id.gitlab_rails["encrypted_settings_key_base"].hex
          openid_connect_signing_key                   = tls_private_key.gitlab_rails_oidc.private_key_pem
          active_record_encryption_primary_key         = [random_password.gitlab_rails["active_record_encryption_primary_key"].result]
          active_record_encryption_deterministic_key   = [random_password.gitlab_rails["active_record_encryption_deterministic_key"].result]
          active_record_encryption_key_derivation_salt = random_password.gitlab_rails["active_record_encryption_key_derivation_salt"].result
        }
      })
    }
    "gitlab/root" = {
      password = random_password.gitlab["root"].result
    }
    "gitlab/shell" = {
      secret = random_password.gitlab["shell"].result
    }
    "gitlab/shell-host-keys" = merge([
      for type, key in tls_private_key.gitlab_ssh_host : {
        "ssh_host_${type}_key"     = key.private_key_openssh
        "ssh_host_${type}_key.pub" = key.public_key_openssh
      }
    ]...)
    "gitlab/gitaly" = {
      token = random_password.gitlab["gitaly"].result
    }
    "gitlab/workhorse" = {
      shared_secret = random_id.gitlab["workhorse"].b64_std
    }
    "gitlab/registry-auth" = {
      "registry-auth.key" = tls_private_key.gitlab_registry_auth.private_key_pem
      "registry-auth.crt" = tls_self_signed_cert.gitlab_registry_auth.cert_pem
    }
    "gitlab/registry-http" = {
      secret = base64encode(lower(random_password.gitlab["registry_http"].result))
    }
    "gitlab/registry-notification" = {
      secret = jsonencode([random_password.gitlab["registry_notification"].result])
    }
  }
}

resource "vault_kv_secret_v2" "gitlab" {
  for_each = local.gitlab_vault_secrets

  mount = vault_mount.kvv2.path
  # A destroy removes the path for good: without it KV v2 keeps the metadata of a deleted key
  delete_all_versions = true
  name                = each.key
  data_json           = jsonencode(each.value)
}

resource "vault_kv_secret_v2" "gitlab_runner" {
  count = var.gitlab_runner_token_var == null ? 0 : 1

  mount = vault_mount.kvv2.path
  name  = "gitlab/runner"
  data_json = jsonencode({
    runner_token = var.gitlab_runner_token_var
  })
}

# -----------------------------------------------------------------------------
# CrowdSec Secrets
# -----------------------------------------------------------------------------

# Auto-registration token of the CrowdSec LAPI on the edge LXC. The cluster agents read it
# from Vault, the edge host gets the same value in its token file by hand
# (k8s/config/crowdsec/README.md).
resource "random_password" "crowdsec_registration_token" {
  length  = 48
  special = false
}

resource "vault_kv_secret_v2" "crowdsec_lapi_secret" {
  mount = vault_mount.kvv2.path
  name  = "crowdsec/lapi"
  data_json = jsonencode({
    registration_token = random_password.crowdsec_registration_token.result
  })
}

# -----------------------------------------------------------------------------
# Files Secrets
# -----------------------------------------------------------------------------

resource "vault_kv_secret_v2" "files_oidc_secret" {
  mount = vault_mount.kvv2.path
  name  = "files/oidc"
  data_json = jsonencode({
    client_secret = keycloak_openid_client.files.client_secret
  })
}
