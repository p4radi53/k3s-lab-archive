# Token is read from the HCLOUD_TOKEN environment variable.
# Never put it in a file in this repo.
provider "hcloud" {}

# Token is read from the CLOUDFLARE_API_TOKEN environment variable.
provider "cloudflare" {}
