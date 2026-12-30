# frozen_string_literal: true

# This file should contain all the record creation needed to seed the database with its default values.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).
#
# Examples:
#
#   movies = Movie.create([{ name: "Star Wars" }, { name: "Lord of the Rings" }])
#   Character.create(name: "Luke", movie: movies.first)

require 'csv'
include Species
include Gender

class SeedHelper
  @batch_size = 1_000
  @geography = ''

  def geographies
    directory = Rails.root.join('lib/seeds/geographies')
    if ENV['geographies'] == 'all'
      all_files = Dir.glob("#{directory}/*[!_]*.csv")
      geographies = all_files.map do |file|
        File.basename(file, '.csv') # This removes the .csv extension directly
      end
      geographies_string = geographies.join(', ')
      puts "geographies=#{geographies_string}"
      return geographies_string
    elsif ENV['geographies']
      geographies = ENV['geographies'].split(',').map(&:strip)
      geographies.each do |geography|
        throw "Unknown geography '#{geography}'" unless directory.join("#{geography}.csv").exist?
      end
      return geographies
    end
    []
  end

  def init
    unless ENV['globals'] || ENV['geographies']
      puts "INFO: db:seed requires at least one parameter to run. Available parameters are:
  globals=yes # Seeds non-geographical data such as monsters, items, etc
  geographies=Sweden,Norway # Instructs which geographies to seed locations for
To update only monsters, items and trade offers, use rake content:preview and rake content:apply."
      exit
    end

    puts 'Seeding the database... This might take a while.'
    execution_time = Benchmark.measure do
      if ENV['globals']
        seed(:game_content)
        seed(:portraits)
        seed(:events)
      end
      if ENV['geographies']
        geographies.each_with_index do |geography, index|
          puts "🌍 Seeding geography #{index + 1} of #{geographies.length} '#{geography}'..."
          @geography = geography
          seed(:real_world_locations)
          seed(:ley_lines)
          seed(:npcs)
          seed(:monster_spawns)
          seed(:renewables)
          seed(:runestones)
        end
        puts "🙀 #{Spook.count} spooks in effect."
      end
    end
    puts "Finished! (#{execution_time.real.round(2).to_fs(:delimited)}s)" if execution_time
  end

  def seed(func)
    count = 0
    execution_time = Benchmark.measure do
      count = method(func).call
    end
    puts "🌱 Seeded #{count.to_fs(:delimited)} #{func.to_s.tr('_', ' ')} in #{execution_time.real.round(2).to_fs(:delimited)} seconds."
  end

  def real_world_locations
    banned_locations = %w[
      way/570719825
      way/893075665
      way/893075667
      way/893075668
    ]
    locations = []
    filename = "#{@geography}.csv"
    csv_text = Rails.root.join('lib', 'seeds', 'geographies', filename).read
    csv = CSV.parse(csv_text, headers: true, encoding: 'UTF-8')
    csv.each do |row|
      next if banned_locations.include? row['ext_id']

      latitude, longitude = row['coordinates'].split
      location = RealWorldLocation.find_or_initialize_by(ext_id: row['ext_id'])
      location.assign_attributes(
        type: RealWorldLocation.types[:unassigned],
        coordinates: "POINT(#{longitude} #{latitude})",
        latitude: latitude,
        longitude: longitude,
        tags: parse_tags(row['tags']),
        source_file: filename,
        region: @geography,
      )

      # Assign some location types based on tags
      location.type = RealWorldLocation.types[:castle] if suitable_for_castle(location)

      # Assign remaining location types randomly
      if location.type == RealWorldLocation.types[:unassigned]
        type_index = location.deterministic_rand(1..1_000)

        # Control points
        location.type = RealWorldLocation.types[:ley_line] if type_index.in? 1..70

        # Shops and NPCs
        location.type = RealWorldLocation.types[:shop] if type_index.in? 100..180
        location.type = RealWorldLocation.types[:observatory] if type_index.in? 200..201
        location.type = RealWorldLocation.types[:treehouse] if type_index.in? 210..211

        # Collectibles
        location.type = RealWorldLocation.types[:renewable] if type_index.in? 800..802
        location.type = RealWorldLocation.types[:runestone] if type_index.in? 900..907
      end

      locations << location
    end
    import(RealWorldLocation, locations, bulk: false)

    # TODO: Delete any locations that are not in the geography file
  end

  # Monsters, items and trade offers. Several of the other seeds need them, so problems stop the seeding.
  def game_content
    report = GameContent::Import.new.apply
    raise "Game content was not seeded\n#{report}" if report.problems?

    puts "📜 Game content: #{report.summary}."
    report.changes.size
  end

  def portraits
    # TODO: Maybe get rid of the portraits table, and move definitions to a new helper class
    portraits = []
    portraits << Portrait.new(name: 'alchemist', species: %w[human], genders: %w[m x], groups: %w[alchemist castle])
    portraits << Portrait.new(name: 'barbarian', species: %w[human elf], genders: %w[m x], groups: %w[armorer])
    portraits << Portrait.new(name: 'barbute', species: %w[human dwarf giant troll goblin kenku], genders: %w[m x], groups: %w[armorer castle])
    portraits << Portrait.new(name: 'bird-mask', species: %w[human goblin kenku], genders: %w[f m x], groups: %w[jeweller magic])
    portraits << Portrait.new(name: 'bird-mask', species: %w[human], genders: %w[f x], groups: %w[alchemist])
    portraits << Portrait.new(name: 'cleo', species: %w[human], genders: %w[f x], groups: %w[alchemist jeweller magic])
    portraits << Portrait.new(name: 'cowled', species: %w[human goblin kenku], genders: %w[f m x], groups: %w[armorer equipment jeweller magic])
    portraits << Portrait.new(name: 'djinn', species: %w[djinn], genders: %w[m], groups: %w[alchemist armorer druid equipment jeweller magic])
    portraits << Portrait.new(name: 'dwarf', species: %w[dwarf], genders: %w[f m x], groups: %w[armorer equipment jeweller castle])
    portraits << Portrait.new(name: 'elf', species: %w[elf], genders: %w[f], groups: %w[armorer])
    portraits << Portrait.new(name: 'elf', species: %w[elf], genders: %w[f m x], groups: %w[alchemist druid equipment jeweller magic])
    portraits << Portrait.new(name: 'fox', species: %w[fox], genders: %w[f m x], groups: %w[druid])
    portraits << Portrait.new(name: 'eyepatch', species: %w[human], genders: %w[f m x], groups: %w[equipment jeweller magic castle])
    portraits << Portrait.new(name: 'goblin', species: %w[goblin], genders: %w[f m x], groups: %w[equipment])
    portraits << Portrait.new(name: 'hood', species: %w[human goblin kenku], genders: %w[f m x], groups: %w[equipment jeweller magic])
    portraits << Portrait.new(name: 'kenku', species: %w[kenku], genders: %w[f m x], groups: %w[alchemist armorer equipment jeweller magic castle])
    portraits << Portrait.new(name: 'monk', species: %w[human dwarf giant], genders: %w[m], groups: %w[armorer equipment jeweller magic castle])
    portraits << Portrait.new(name: 'nun', species: %w[human dwarf giant], genders: %w[f], groups: %w[armorer equipment jeweller magic castle])
    portraits << Portrait.new(name: 'pig-face', species: %w[human], genders: %w[m], groups: %w[armorer equipment castle])
    portraits << Portrait.new(name: 'pig-face', species: %w[giant troll], genders: %w[f m x], groups: %w[armorer equipment jeweller magic])
    portraits << Portrait.new(name: 'troll', species: %w[giant troll], genders: %w[m], groups: %w[armorer equipment])
    portraits << Portrait.new(name: 'vampire', species: %w[human elf], genders: %w[f], groups: %w[magic])
    portraits << Portrait.new(name: 'visored-helm', species: %w[human elf], genders: %w[f m x], groups: %w[castle])
    portraits << Portrait.new(name: 'witch', species: %w[human elf dwarf giant troll goblin], genders: %w[f], groups: %w[druid magic])
    portraits << Portrait.new(name: 'wizard', species: %w[human dwarf], genders: %w[m x], groups: %w[druid magic])
    # portraits << Portrait.new(name: '', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])

    # portraits << Portrait.new(name: 'bandit', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'blob', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'cheshire-cat', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'golem', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'iron-mask', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'mad-scientist', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'mecha-head', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'ninja', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'ogre', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'orc', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'overlord', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'sleepy', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'tear-tracks', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'totem', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    # portraits << Portrait.new(name: 'vampire-lord', species: %w[human elf dwarf giant troll goblin kenku other], genders: %w[f m x], groups: %w[alchemist armorer castle druid equipment jeweller magic])
    count = import(Portrait, portraits)

    # Post-import validation
    Species::SPECIES.each do |species|
      Gender::GENDERS.each do |gender|
        next if species == 'djinn' && gender != 'm' # All djinn are male

        Npc::SHOP_TYPES.each do |group|
          if group == 'alchemist' && !species.in?(Species::DISTRIBUTION['alchemist'].map(&:first))
            next
          elsif group == 'castle' && !species.in?(Species::DISTRIBUTION['castle'].map(&:first))
            next
          elsif group == 'druid' && !species.in?(Species::DISTRIBUTION['druid'].map(&:first))
            next
          elsif !species.in?(Species::DISTRIBUTION['default'].map(&:first))
            next
          end

          test = Portrait.where(':species = ANY(species) AND :gender = ANY(genders) and :group = ANY(groups)',
                                  species: species, gender: gender, group: group,)
          # puts "👤 #{test.count} portrait options for #{species} #{gender} #{group}" if ENV['verbose']
          puts "⚠️  Warning: No portrait match for #{species} #{gender} #{group}" if test.empty?
        end
      end
    end
    count
  end

  def events
    full_moon_event = Event.find_or_create_by(name: 'Full moon')
    full_moon_event.update!(
      description: 'The moon is full! Beware, traveler, for werewolves roam the lands beneath the silvered light. Sages search for a cure for the were-sickness.',
    )
    night_time_event = Event.find_or_create_by(name: 'Night time')
    night_time_event.update!(
      description: "As night falls, the undead rise. Brave the darkness to encounter unique monsters only found under the moon's gaze. Will you prevail against the night's shadows?",
      start_at: 100.years.ago,
    )
    Event.count
  end

  def npcs
    npcs = []
    RealWorldLocation.available.for_shop.where(region: @geography).find_each do |rwl|
      npc = Npc.new({
                      role: 'shopkeeper',
                      real_world_location_id: rwl.id,
                      coordinates: rwl.coordinates,
                    })
      random_digit = rwl.deterministic_rand(100)
      npc.shop_type = if random_digit.in? 1..20
                        'magic'
                      elsif random_digit.in? 21..45
                        'jeweller'
                      elsif random_digit.in? 46..70
                        'equipment'
                      else
                        'armorer'
                      end
      npcs << npc
    end
    import(Npc, npcs, bulk: false, recycle_locations: 'shop')

    npcs = []
    RealWorldLocation.available.for_castle.where(region: @geography).find_each do |rwl|
      npc = Npc.new({
                      role: 'castle',
                      shop_type: 'castle',
                      real_world_location_id: rwl.id,
                      coordinates: rwl.coordinates,
                    })
      npcs << npc
    end
    import(Npc, npcs, bulk: false, recycle_locations: 'castle')

    npcs = []
    RealWorldLocation.available.for_treehouse.where(region: @geography).find_each do |rwl|
      npc = Npc.new({
                      role: 'druid',
                      shop_type: 'druid',
                      real_world_location_id: rwl.id,
                      coordinates: rwl.coordinates,
                    })
      npcs << npc
    end
    import(Npc, npcs, bulk: false, recycle_locations: 'treehouse')

    npcs = []
    RealWorldLocation.available.for_observatory.where(region: @geography).find_each do |rwl|
      npc = Npc.new({
                      role: 'alchemist',
                      shop_type: 'alchemist',
                      real_world_location_id: rwl.id,
                      coordinates: rwl.coordinates,
                    })
      npcs << npc
    end
    import(Npc, npcs, bulk: false, recycle_locations: 'observatory')

    npcs = []
    RealWorldLocation.available.for_castle.where(region: @geography).find_each do |rwl|
      npc = Npc.new({
                      role: 'castle',
                      shop_type: 'castle',
                      real_world_location_id: rwl.id,
                      coordinates: rwl.coordinates,
                    })
      npcs << npc
    end
    import(Npc, npcs, bulk: false, recycle_locations: 'castle')

    Npc.count
  end

  def ley_lines
    ley_lines = []
    RealWorldLocation.available.for_ley_line.where(region: @geography).find_each do |rwl|
      ley_line = LeyLine.new({
                               real_world_location_id: rwl.id,
                               coordinates: rwl.coordinates,
                             })
      ley_lines << ley_line
    end
    import(LeyLine, ley_lines, bulk: false, recycle_locations: 'ley_line')
  end

  def monster_spawns
    monster_spawns = []
    locations = RealWorldLocation.available.for_monster_spawn.where(region: @geography).pluck(:id).shuffle
    monster_spawn_target_count = 10 # MonsterSpawn.min_active_monster_spawns(@geography)
    monster_spawn_target_count.times do |counter|
      monster_spawn = MonsterSpawn.new(
        status: MonsterSpawn.statuses[:active],
        real_world_location_id: locations.pop,
        created_at: (counter.hours + rand(0..59).minutes).ago,
      )
      monster_spawns << monster_spawn
    end
    import(MonsterSpawn, monster_spawns, bulk: false, pre_validate: true, validate: false)
  end

  def renewables
    renewables = []
    RealWorldLocation.available.for_renewable.where(region: @geography).find_each do |rwl|
      renewables << Renewable.new({
                                    real_world_location_id: rwl.id,
                                    coordinates: rwl.coordinates,
                                  })
    end
    import(Renewable, renewables, bulk: false, pre_validate: true)
  end

  def runestones
    runestones = []
    templates = RunestonesHelper.all

    RealWorldLocation.available.for_runestone.where(region: @geography).find_each do |rwl|
      random_index = rwl.deterministic_rand(templates.length)
      template = templates[random_index]

      runestone = Runestone.new({
                                  name: template.name,
                                  runestone_id: template.id,
                                  real_world_location_id: rwl.id,
                                })
      runestones << runestone
    end
    import(Runestone, runestones, pre_validate: false, validate: true)
  end

  private

  # Split into two (bulk- and non-bulk) import methods?
  def import(model, data, bulk: true, pre_validate: true, validate: true, skip_duplicates: false, recycle_locations: '', recursive: false)
    count_before_seeding = model.count
    discarded_locations = []

    if bulk
      data_to_import = []
      if pre_validate
        data.each do |o|
          if o.valid?
            data_to_import << o
          elsif ENV['verbose']
            puts "🛑 #{o.errors.inspect}"
            puts "Detail: #{o.inspect}"
          end
        end
      else
        data_to_import = data
      end
      model.import(data_to_import, batch_size: @batch_size, validate: validate, on_duplicate_key_ignore: skip_duplicates, recursive: recursive)
      ActiveRecord::Base.connection.reset_pk_sequence!(model.name)
    else
      data.each do |o|
        if o.valid?
          o.save!
          next
        end
        if recycle_locations != '' && o.errors[:coordinates].present?
          discarded_locations << o.real_world_location_id
          next
        end
        puts "🛑 #{o.errors.inspect}" if ENV['verbose']
        puts "Detail: #{o.inspect}" if ENV['verbose']
      end
      unless discarded_locations.empty?
        RealWorldLocation.where(id: discarded_locations).update!(type: RealWorldLocation.types[:unassigned])
        puts "♻️  Recycled #{discarded_locations.size} real world locations ('#{recycle_locations}'=>'#{RealWorldLocation.types[:unassigned]}')" if ENV['verbose']
      end
    end

    model.count - count_before_seeding
  end

  def parse_tags(tags_str)
    tags_str.split(';').map do |tag|
      if tag.include? ':'
        key, value = tag.match(/(.*):(.*)/).captures
      else
        key, value = tag, nil
      end
      { key => value }
    end.reduce({}, :merge)
  end

  def suitable_for_runestone
    # TODO?
  end

  def suitable_for_castle(location)
    return true if location.tagged?('building', 'castle')
    return true if location.tagged?('historic', 'castle')
    return true if location.tagged?('historic', 'fort')
    return true if location.tagged?('castle_type')
    return true if location.tagged?('building', 'palace')
    return true if location.tagged?('tower:type', 'defensive')
    return true if location.tagged?('wall', 'castle_wall')

    false
  end
end

# Test config
if Rails.env.test?
  ENV['globals'] = 'yes'
  ENV['geographies'] = '_Test-Geography'
end

# Execute
seed_helper = SeedHelper.new
seed_helper.init
