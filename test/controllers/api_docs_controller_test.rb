# frozen_string_literal: true

require 'test_helper'

class ApiDocsControllerTest < ActionDispatch::IntegrationTest
  test 'serves Swagger UI with pinned, integrity checked files' do
    get '/docs'

    assert_response :success
    assert_equal 'text/html', response.media_type
    assert_includes response.body, 'SwaggerUIBundle'
    assert_includes response.body, '/docs/openapi.json'
    assets = response.body.scan(/<(?:script|link)[^>]+https:[^>]+>/)
    assert_equal 2, assets.size
    assets.each do |tag|
      assert_match(/swagger-ui-dist@\d+\.\d+\.\d+/, tag)
      assert_includes tag, 'integrity="sha256-'
    end
  end

  test 'remembers what was authorized and starts with a location filled in' do
    get '/docs'

    assert_includes response.body, 'persistAuthorization: true'
    assert_includes response.body, "preauthorizeApiKey('geolocation', '59.926097 10.702654')"
  end

  test 'describes every API route' do
    get '/docs/openapi.json'

    assert_response :success
    described = response.parsed_body['paths'].flat_map do |path, operations|
      operations.keys.map { |verb| "#{verb.upcase} #{path}" }
    end
    routed = Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.delete_suffix('(.:format)')
      "#{route.verb} #{path.gsub(/:(\w+)/, '{\1}')}" if path.start_with?('/api/v1/')
    end

    assert_equal routed.sort, described.sort
  end

  test 'describes path parameters, request bodies and the headers to authorize with' do
    get '/docs/openapi.json'

    description = response.parsed_body
    buy = description.dig('paths', '/api/v1/npcs/{npc_id}/trade_offers/{trade_offer_id}/buy', 'post')
    assert_equal %w[npc_id trade_offer_id], buy['parameters'].pluck('name')
    assert buy.dig('requestBody', 'content', 'application/json')
    assert_nil description.dig('paths', '/api/v1/home', 'get', 'requestBody')

    schemes = description.dig('components', 'securitySchemes')
    assert_equal 'bearer', schemes.dig('token', 'scheme')
    assert_equal 'Geolocation', schemes.dig('geolocation', 'name')
    assert_equal [{ 'token' => [], 'geolocation' => [] }], description['security']
  end
end
