# frozen_string_literal: true

# Swagger UI for trying the API by hand, at /docs. Only routed in development and test.
# Kept outside /api, so that OliveBranch leaves the keys of the description alone.
class ApiDocsController < ApplicationController
  def show
    send_file Rails.root.join('app/views/api_docs/index.html'), type: 'text/html', disposition: 'inline'
  end

  def openapi
    render json: OpenapiDescription.new(Rails.application.routes).to_h
  end
end
