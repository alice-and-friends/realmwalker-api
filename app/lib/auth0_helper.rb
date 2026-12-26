# frozen_string_literal: true

require 'jwt'
require 'net/http'

class Auth0Helper

  # Auth0 Client Objects
  Error = Struct.new(:message, :status)

  # Auth0 can't be reached, or what it sent is unusable. JWKError is about its keys, not about the token.
  UNAVAILABLE_ERRORS = [SocketError, SystemCallError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, Net::ProtocolError,
                        Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, JSON::ParserError, JWT::JWKError].freeze

  # Token = Struct.new(:token) do
  #   def validate_permissions(permissions)
  #     required_permissions = Set.new permissions
  #     scopes = token[0]['scope']
  #     token_permissions = scopes.present? ? Set.new(scopes.split(' ')) : Set.new
  #     required_permissions <= token_permissions
  #   end
  # end

  # Helper Functions
  def self.domain_url
    "https://#{ENV.fetch('AUTH0_DOMAIN')}/"
  end

  def self.decode_token(token, jwks_hash)
    JWT.decode(token, nil, true, {
                 algorithm: 'RS256',
                 iss: domain_url,
                 verify_iss: true,
                 aud: ENV.fetch('AUTH0_AUDIENCE'),
                 verify_aud: true,
                 jwks: { keys: jwks_hash[:keys] },
               })
  end

  # Get JSON Web Key Set from Auth0
  def self.jwks
    jwks_uri = URI("#{domain_url}.well-known/jwks.json")
    Net::HTTP.get_response jwks_uri
  end

  # Token Validation
  def self.validate_token(token)
    jwks_response = jwks

    unless jwks_response.is_a? Net::HTTPSuccess
      return [nil, unavailable]
    end

    jwks_hash = JSON.parse(jwks_response.body).deep_symbolize_keys

    decoded_token = decode_token(token, jwks_hash)

    [decoded_token, nil]
  rescue *UNAVAILABLE_ERRORS => e # First: a JWKError is a DecodeError too
    [nil, unavailable(e)]
  rescue JWT::DecodeError
    [nil, Error.new('Bad credentials', :unauthorized)]
  end

  # Not :unauthorized: the token may be fine, so the client shouldn't log the player out
  def self.unavailable(cause = nil)
    Rails.logger.warn "⚠️ Auth0 can't be reached or sent something unusable: #{cause.class}" if cause
    Error.new('Unable to verify credentials', :internal_server_error)
  end

  # Returns the user data, or nil and an Error
  def self.get_user(access_token)
    uri = URI("#{domain_url}userinfo")
    req = Net::HTTP::Get.new(uri)
    req['Authorization'] = "Bearer #{access_token}"
    res = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) do |http|
      http.request(req)
    end

    case res
    when Net::HTTPSuccess then [Auth0UserData.new(JSON.parse(res.body, symbolize_names: true)), nil]
    when Net::HTTPUnauthorized, Net::HTTPForbidden then [nil, Error.new('Bad credentials', :unauthorized)] # E.g. a revoked login
    when Net::HTTPTooManyRequests then [nil, Error.new('Too many requests', :too_many_requests)]
    else [nil, unavailable]
    end
  rescue *UNAVAILABLE_ERRORS => e
    [nil, unavailable(e)]
  end
end
