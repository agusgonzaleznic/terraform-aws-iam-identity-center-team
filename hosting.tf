# Amplify Hosting for the React app, without a connected repository. Terraform
# owns the app, its branch, rewrites and response headers; the built frontend is
# uploaded by tools/deploy-frontend.sh, because building it needs the values
# this module outputs.

locals {
  # Upstream's customHttp.yml.
  hosting_headers = {
    "Strict-Transport-Security" = "max-age=31536000; includeSubDomains"
    "X-Frame-Options"           = "SAMEORIGIN"
    "X-XSS-Protection"          = "1; mode=block"
    "X-Content-Type-Options"    = "nosniff"
    "Content-Security-Policy"   = "default-src 'self'; img-src 'self' data:; connect-src https://*.amazonaws.com https://*.amazoncognito.com wss://*.amazonaws.com; font-src 'self' data:; style-src 'self' 'unsafe-inline';"
  }
}

resource "aws_amplify_app" "this" {
  name        = var.name
  description = "Temporary Elevated Access Management Application"
  platform    = "WEB"

  custom_headers = yamlencode({
    customHeaders = [{
      pattern = "**"
      headers = [for k, v in local.hosting_headers : { key = k, value = v }]
    }]
  })

  custom_rule {
    source = "/<*>"
    status = "404"
    target = "/index.html"
  }

  custom_rule {
    source = "</^[^.]+$|\\.(?!(css|gif|ico|jpg|js|png|txt|svg|woff|ttf|map|json)$)([^.]+$)/>"
    status = "200"
    target = "/index.html"
  }

  tags = local.tags
}

resource "aws_amplify_branch" "main" {
  app_id      = aws_amplify_app.this.id
  branch_name = "main"
  stage       = "PRODUCTION"
  tags        = local.tags
}
