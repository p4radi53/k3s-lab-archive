resource "cloudflare_r2_bucket" "velero" {
  account_id = var.cloudflare_account_id
  name       = "${var.project}-velero"
  location   = "weur"

  lifecycle {
    prevent_destroy = true # holds the backups a rebuild restores from
  }
}

resource "cloudflare_r2_bucket" "minecraft" {
  account_id = var.cloudflare_account_id
  name       = "${var.project}-minecraft"
  location   = "weur"

  lifecycle {
    prevent_destroy = true # holds the Minecraft world backups
  }
}
