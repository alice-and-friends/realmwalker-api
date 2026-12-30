# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class Api::V1::HomeControllerTest < ActionDispatch::IntegrationTest
  test 'get home' do
    get '/api/v1/home', headers: generate_headers
    assert_equal 200, status
    assert response.parsed_body['serverTime']
    assert_instance_of Array, response.parsed_body['events']['active']
    assert_instance_of Array, response.parsed_body['events']['upcoming']
    assert_not response.parsed_body['locations'].empty?
  end

  def events_at(*time)
    Timecop.freeze(Time.utc(*time)) { get '/api/v1/home', headers: generate_headers }
    response.parsed_body['events']
  end

  test 'the active events, with when they started and finish' do
    events = events_at(2027, 1, 13, 22) # 23:00 in Oslo
    assert_equal 'Europe/Oslo', events['eventsTimezone']
    times = events['active'].map { |event| [event['name'], Time.zone.parse(event['startAt']), Time.zone.parse(event['finishAt'])] }
    assert_equal [
      ['Full moon', Time.utc(2027, 1, 13), Time.utc(2027, 1, 16)],
      ['Night time', Time.utc(2027, 1, 13, 20), Time.utc(2027, 1, 14, 7)],
    ], times
    assert(events['active'].all? { |event| event['active'] && event['description'].present? })
  end

  test 'upcoming events' do
    events = events_at(2027, 1, 12, 12)
    assert_empty events['active']
    assert_equal ['Full moon', 'Night time'], events['upcoming'].pluck('name')
  end

  test 'events on server time are still there when the time zone cannot be found' do
    failing = ->(*) { raise 'No answer' }
    events = DateTimeHelper.stub(:timezone_at_coordinates, failing) { events_at(2027, 1, 13, 22) }
    assert_equal ['Full moon'], events['active'].pluck('name')
  end
end
