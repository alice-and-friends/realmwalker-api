# frozen_string_literal: true

# The OpenAPI description behind Swagger UI, made from the routes, so it can't fall behind them.
# It says which endpoints there are, not which fields they take or return.
class OpenapiDescription
  PREFIX = '/api/v1/'
  VERBS_WITH_BODY = %w[post put patch].freeze

  def initialize(routes)
    @routes = routes.routes
  end

  def to_h
    {
      openapi: '3.0.3',
      info: {
        title: 'RealmWalker API',
        version: 'v1',
        description: 'Press Authorize and fill in a token (the Bearer token from a request the app makes). ' \
                     'The location is filled in already, as "latitude longitude". Request bodies use camelCase keys.',
      },
      paths: paths,
      components: {
        securitySchemes: {
          token: { type: 'http', scheme: 'bearer' },
          geolocation: { type: 'apiKey', in: 'header', name: 'Geolocation' },
        },
      },
      security: [{ token: [], geolocation: [] }],
    }
  end

  private

  def paths
    @routes.each_with_object({}) do |route, paths|
      path = route.path.spec.to_s.delete_suffix('(.:format)')
      next unless path.start_with?(PREFIX)

      verb = route.verb.downcase
      (paths[path.gsub(/:(\w+)/, '{\1}')] ||= {})[verb] = operation(route, verb, path)
    end
  end

  def operation(route, verb, path)
    operation = {
      tags: [route.defaults[:controller].delete_prefix('api/v1/')],
      summary: route.defaults[:action].humanize,
      parameters: path.scan(/:(\w+)/).flatten.map { |name| path_parameter(name) },
      responses: { default: { description: 'See the controller' } },
    }
    operation[:requestBody] = { content: { 'application/json' => { schema: { type: 'object' } } } } if VERBS_WITH_BODY.include?(verb)
    operation
  end

  def path_parameter(name)
    { name: name, in: 'path', required: true, schema: { type: 'string' } }
  end
end
