# frozen_string_literal: true

module GameContent
  # Makes each shop's offers match its _buy and _sell columns. An offer belongs to a shop and an item. Players don't own
  # offers, so one that is no longer in the sheet is deleted.
  class TradeOfferImporter
    SHOPS = %w[alchemist armorer castle druid elf equipment jeweller magic].freeze
    PRICE_COLUMN = /\A(?<shop>.+)_(?:buy|sell)\z/.freeze
    COLUMNS = (SHOPS.product(%w[buy sell]).map { |shop, side| "#{shop}_#{side}" } - %w[elf_buy]).freeze

    def initialize(sheet, items:, report:)
      @sheet = sheet
      @item_sheet = items
      @report = report
    end

    def call
      refuse_unknown_shops
      @items = Item.all.index_by(&:id)
      rows = sellable_rows
      SHOPS.each { |shop| import_shop(shop, rows) }
      refuse_infinite_money
    end

    private

    def refuse_unknown_shops
      shops = @sheet.headers.filter_map { |header| header[PRICE_COLUMN, :shop] }.uniq
      (shops - SHOPS).each { |shop| @report.problem("#{@sheet.file_name}: unknown shop '#{shop}'") }
    end

    def sellable_rows
      @sheet.rows.select do |row|
        item_row = @item_sheet.find(row.id)
        if item_row.nil?
          row.problem("there is no item #{row.id}")
          next false
        end

        row.note("the item is called #{item_row.name} in #{@item_sheet.file_name}") if item_row.name != row.name
        row.note('is a draft, so its offers are left out') if item_row.draft?
        item_row.live? && @items.key?(row.id)
      end
    end

    def import_shop(shop, rows)
      list = TradeOfferList.find_or_create_by!(name: shop)
      existing = list.trade_offers.order(:id).group_by(&:item_id)

      rows.each do |row|
        prices = { buy_offer: price(row, "#{shop}_buy"), sell_offer: price(row, "#{shop}_sell") }
        next if prices.values.none?

        offer = existing[row.id]&.shift || TradeOffer.new(trade_offer_list: list, item: @items[row.id])
        offer.assign_attributes(prices)
        save(offer, shop)
      end
      existing.values.flatten.each { |offer| delete(offer, shop) }
    end

    def price(row, column)
      row.price(column) if @sheet.headers.include?(column)
    end

    # Without validation, because raising two shops' prices could look like infinite money halfway. See refuse_infinite_money.
    def save(offer, shop)
      return unless offer.changed?

      action = offer.new_record? ? :create : :update
      details = offer.changes.slice('buy_offer', 'sell_offer').map do |side, (before, after)|
        "#{side} #{before.inspect} → #{after.inspect}"
      end
      offer.save!(validate: false)
      @report.change(action, 'trade offer', label(offer, shop), details)
    end

    def delete(offer, shop)
      offer.destroy!
      @report.change(:delete, 'trade offer', label(offer, shop))
    end

    def label(offer, shop)
      "#{shop}, #{@items[offer.item_id].name}"
    end

    # The same rule as TradeOffer's own validation, but naming both shops
    def refuse_infinite_money
      TradeOffer.includes(:trade_offer_list).group_by(&:item_id).each do |item_id, offers|
        buyer = offers.select(&:buy_offer).max_by(&:buy_offer)
        seller = offers.select(&:sell_offer).min_by(&:sell_offer)
        next if buyer.nil? || seller.nil? || seller.sell_offer >= buyer.buy_offer

        @report.problem("#{@sheet.file_name}: infinite money with #{@items[item_id].name}: #{seller.trade_offer_list.name} " \
                        "sells it for $#{seller.sell_offer} and #{buyer.trade_offer_list.name} buys it for $#{buyer.buy_offer}")
      end
    end
  end
end
