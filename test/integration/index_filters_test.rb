require "test_helper"

class IndexFiltersTest < ActionDispatch::IntegrationTest
  setup do
    @state = State.create!(name: "Filter State", code: "FLS")
    @district = District.create!(name: "Filter District", code: "FLD", state: @state)
    @block = Block.create!(name: "Filter Block", code: "FLB", district: @district)
    @other_block = Block.create!(name: "Other Filter Block", code: "OFB", district: @district)
    @village = Village.create!(name: "Filter Village", code: "FLV", block: @block)
    @other_village = Village.create!(name: "Other Filter Village", code: "OFV", block: @other_block)
    @shg = build_shg("Filter SHG", "FL-SHG", @block, @village)
    @other_shg = build_shg("Other Filter SHG", "OFL-SHG", @other_block, @other_village)

    admin_type = UserType.create!(name: "Filter Admin", code: "ADMIN", level: "state")
    @admin = User.create!(
      name: "Filter Admin",
      email: "filter-admin@example.com",
      login_id: "251",
      mobile: "9876543251",
      user_type: admin_type,
      state: @state,
      password: "secret123",
      active: true
    )
  end

  test "filter options endpoint returns child options for the selected parents" do
    login_as(@admin)

    get location_options_filters_path, params: { block_id: [ @block.id ] }
    assert_response :success

    data = JSON.parse(response.body)
    village_ids = data["villages"].map { |village| village["id"] }
    shg_ids = data["shgs"].map { |shg| shg["id"] }

    assert_includes village_ids, @village.id
    assert_not_includes village_ids, @other_village.id
    assert_includes shg_ids, @shg.id
    assert_not_includes shg_ids, @other_shg.id
    assert_equal @block.id, data["villages"].find { |village| village["id"] == @village.id }["block_id"]
    assert_includes data["blocks"].map { |block| block["id"] }, @other_block.id
  end

  test "index pages show the search box inside the filter form" do
    login_as(@admin)

    [ shg_loans_path, shg_members_path, shgs_path, visit_records_path ].each do |path|
      get path, params: { q: "Filter", block_id: [ @block.id ] }
      assert_response :success
      assert_select "form.filter-grid[data-location-select-filter-remote-value='true'] input[type='search'][name='q'][value='Filter']"
      assert_select "form.server-search-box", false
    end
  end

  test "a selected crp or shg narrows the location options above it" do
    crp = User.create!(
      name: "Filter CRP",
      email: "filter-crp@example.com",
      login_id: "252",
      mobile: "9876543252",
      user_type: UserType.create!(name: "Filter CRP Type", code: "CRP", level: "village"),
      state: @state,
      district: @district,
      password: "secret123",
      active: true
    )
    @other_shg.update_columns(created_by_id: crp.id)
    login_as(@admin)

    get location_options_filters_path, params: { crp_id: [ crp.id ] }
    data = JSON.parse(response.body)
    assert_equal [ @other_block.id ], data["blocks"].map { |block| block["id"] }
    assert_equal [ @other_village.id ], data["villages"].map { |village| village["id"] }
    assert_equal [ @other_shg.id ], data["shgs"].map { |shg| shg["id"] }
    assert_equal [ @state.id ], data["states"].map { |state| state["id"] }

    get location_options_filters_path, params: { shg_id: [ @shg.id ] }
    data = JSON.parse(response.body)
    assert_equal [ @block.id ], data["blocks"].map { |block| block["id"] }
    assert_includes data["shgs"].map { |shg| shg["id"] }, @other_shg.id
  end

  test "filter dropdowns have a type to search box" do
    login_as(@admin)

    get shg_loans_path
    assert_select ".multi-select-menu input.multi-select-search[data-multi-filter-target='search']:not([name])"
  end

  test "excel exports show disabled records" do
    @shg.update_columns(active: false)
    login_as(@admin)

    get export_shgs_path
    rows = CSV.parse(response.body, headers: true)
    assert_equal "Disabled", rows.find { |row| row["SHG"] == @shg.name }["Record Status"]
    assert_equal "Active", rows.find { |row| row["SHG"] == @other_shg.name }["Record Status"]
  end

  test "every export downloads directly and is gzipped when the browser accepts it" do
    login_as(@admin)

    {
      export_shg_loans_path => "Loan Record Status",
      emi_schedule_export_shg_loans_path => "Total Remaining",
      loan_no_check_export_shg_loans_path => "Loan No",
      export_shg_members_path => "Record Status",
      export_shgs_path => "Record Status",
      export_visit_records_path => "Visit Date",
      export_reports_path => "First Collection Date",
      export_users_path => "Username"
    }.each do |path, header|
      get path, headers: { "Accept-Encoding" => "gzip, deflate, br" }
      assert_response :success
      assert_equal "gzip", response.headers["Content-Encoding"], path
      csv = Zlib::GzipReader.new(StringIO.new(response.body)).read
      assert_includes csv.lines.first, header, path

      get path
      assert_nil response.headers["Content-Encoding"], path
      assert_equal csv, response.body, path
    end
  end

  test "visit excel shows the member work" do
    login_as(@admin)

    get export_visit_records_path
    assert_response :success
    assert_includes response.body.lines.first, "Loan No,Work/Activity,Mobile"
  end

  test "member and loan edits cannot change the SHG, member or disbursement date" do
    dc = User.create!(
      name: "Lock DC", email: "lock-dc@example.com", login_id: "255", mobile: "9876543255",
      user_type: UserType.create!(name: "Lock DC Type", code: "DIST_COORDINATOR", level: "district"),
      state: @state, district: @district, password: "secret123", active: true
    )
    @shg.update_columns(linkage_date: Date.new(2026, 9, 10), approval_status: "pending_dc")
    member = ShgMember.create!(
      shg: @shg, occupation: Occupation.create!(name: "Lock Occupation"), activity: Activity.create!(name: "Lock Activity"),
      name: "Lock Member", spouse_father_name: "Lock Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543286", monthly_income: 10_000, aadhaar_no: "123456789086"
    )
    other_member = ShgMember.create!(
      shg: @other_shg, occupation: member.occupation, activity: member.activity,
      name: "Other Lock Member", spouse_father_name: "Other Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543287", monthly_income: 10_000, aadhaar_no: "123456789087"
    )
    loan = ShgLoan.create!(
      shg: @shg, shg_member: member, activity: member.activity, product: Product.create!(name: "Lock Product", code: "LKP"),
      loan_status: LoanStatus.create!(name: "Lock Active", code: "LKA"), created_by: dc,
      distribution_date: Date.new(2026, 9, 10), geography_type: "Rural", loan_term_type: "Monthly",
      loan_term: 3, principal_amount: 3_000, interest_percent: 1.0
    )
    login_as(dc)

    get edit_shg_member_path(member)
    assert_response :success
    assert_select "select[name='shg_member[shg_id]']", false
    assert_select "input[readonly][value='#{@shg.display_name}']"

    patch shg_member_path(member), params: { shg_member: { shg_id: @other_shg.id, name: "Lock Member Renamed" } }
    assert_equal @shg.id, member.reload.shg_id
    assert_equal "Lock Member Renamed", member.name

    get edit_shg_loan_path(loan)
    assert_response :success
    assert_select "select[name='shg_loan[shg_id]'][disabled]"
    assert_select "select[name='shg_loan[shg_member_id]'][disabled]"
    assert_select "input[name='shg_loan[distribution_date]'][readonly]"

    activity_before = loan.activity_id
    patch shg_loan_path(loan), params: { shg_loan: {
      shg_id: @other_shg.id, shg_member_id: other_member.id, distribution_date: "2026-10-01",
      product_id: loan.product_id, geography_type: "Rural", loan_term_type: "Monthly", loan_term: 4,
      principal_amount: 4_000, interest_percent: 1.0
    } }
    loan.reload
    assert_equal [ @shg.id, member.id, Date.new(2026, 9, 10), 4 ], [ loan.shg_id, loan.shg_member_id, loan.distribution_date, loan.loan_term ]
    assert_equal activity_before, loan.activity_id
  end

  test "loan form shows the disbursement date from the SHG, read only" do
    dc = User.create!(
      name: "Filter DC", email: "filter-dc@example.com", login_id: "254", mobile: "9876543254",
      user_type: UserType.create!(name: "Filter DC Type", code: "DIST_COORDINATOR", level: "district"),
      state: @state, district: @district, password: "secret123", active: true
    )
    login_as(dc)

    get new_shg_loan_path
    assert_response :success
    assert_select "input[name='shg_loan[distribution_date]'][readonly]"
  end

  test "emi schedule excel has one line per loan with totals and month columns" do
    # Before any installment date, so only the recorded payment counts as collected.
    travel_to Time.zone.local(2026, 9, 1)
    @other_shg.update_columns(linkage_date: Date.new(2026, 8, 25))
    member = ShgMember.create!(
      shg: @other_shg, occupation: Occupation.create!(name: "Excel Occupation"), activity: Activity.create!(name: "Excel Activity"),
      name: "Excel Member", spouse_father_name: "Excel Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543283", monthly_income: 10_000, aadhaar_no: "123456789083"
    )
    loan = ShgLoan.create!(
      shg: @other_shg, shg_member: member, activity: member.activity,
      loan_status: LoanStatus.create!(name: "Excel Active", code: "EXA"), created_by: @admin,
      distribution_date: Date.new(2026, 8, 25), geography_type: "Rural", loan_term_type: "Monthly",
      loan_term: 2, principal_amount: 2_000, interest_percent: 1.0
    )
    first_emi = loan.shg_loan_emis.find_by(installment_no: 1)
    # Saved date still on the old rule, and part of the first EMI paid.
    first_emi.update_columns(due_date: Date.new(2026, 9, 25), paid_amount: 600)
    login_as(@admin)

    get emi_schedule_export_shg_loans_path
    rows = CSV.parse(response.body, headers: true).select { |row| row["Member"] == "Excel Member" }
    assert_equal 1, rows.size
    row = rows.first
    assert_not_includes rows.first.headers, "Linkage Date"
    assert_equal "25/10/2026", row["First Collection Date"]
    assert_equal 2_000, row["Principal"].to_d
    assert_equal 30, row["Interest"].to_d
    assert_equal 600, row["Total Collected"].to_d
    assert_equal 20, row["Interest Collected"].to_d
    assert_equal 580, row["Principal Collected"].to_d
    assert_equal 1_430, row["Total Remaining"].to_d
    assert_equal 1_420, row["Principal Remaining"].to_d
    assert_equal 10, row["Interest Remaining"].to_d

    assert_equal 1_020, row["Oct 2026 Due"].to_d
    assert_equal 1_010, row["Nov 2026 Due"].to_d
    assert_nil row["Sep 2026 Due"]
    assert_not rows.first.headers.any? { |header| header.end_with?(" Paid", " Remaining") && header.match?(/\A[A-Z][a-z]{2} \d{4} /) }

    get emi_schedule_export_shg_loans_path(collection_from: "2026-11", collection_to: "2026-11")
    ranged = CSV.parse(response.body, headers: true)
    assert_equal [ "Nov 2026 Due" ], ranged.headers.grep(/\A[A-Z][a-z]{2} \d{4} Due\z/)
    assert_equal 1_010, ranged.find { |r| r["Member"] == "Excel Member" }["Nov 2026 Due"].to_d

    get emi_schedule_export_shg_loans_path(collection_from: "2027-05", collection_to: "2027-06")
    assert_nil CSV.parse(response.body, headers: true).find { |r| r["Member"] == "Excel Member" }
  end

  test "collection excel has one line per loan with the chosen months in the last 3 columns" do
    travel_to Time.zone.local(2026, 9, 1)
    @other_shg.update_columns(linkage_date: Date.new(2026, 8, 25))
    member = ShgMember.create!(
      shg: @other_shg, occupation: Occupation.create!(name: "Collection Occupation"), activity: Activity.create!(name: "Collection Activity"),
      name: "Collection Member", spouse_father_name: "Collection Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543284", monthly_income: 10_000, aadhaar_no: "123456789084"
    )
    loan = ShgLoan.create!(
      shg: @other_shg, shg_member: member, activity: member.activity,
      loan_status: LoanStatus.create!(name: "Collection Active", code: "COA"), created_by: @admin,
      distribution_date: Date.new(2026, 8, 25), geography_type: "Rural", loan_term_type: "Monthly",
      loan_term: 4, principal_amount: 4_000, interest_percent: 1.0
    )
    # Saved date still on the old rule; part of the first EMI paid.
    loan.shg_loan_emis.find_by(installment_no: 1).update_columns(due_date: Date.new(2026, 9, 25), paid_amount: 600)
    member.update_columns(loan_no: "#{ShgMember::LOAN_NO_PREFIX}-1469")
    login_as(@admin)

    get collection_export_shg_loans_path(collection_from: "2026-10", collection_to: "2026-11")
    assert_response :success
    rows = CSV.parse(response.body, headers: true)
    assert_equal [ "Oct 2026 - Nov 2026 Demand", "Oct 2026 - Nov 2026 Collected", "Oct 2026 - Nov 2026 Pending",
      "Demand till Nov 2026", "Collected till Nov 2026", "Pending till Nov 2026" ], rows.headers.last(6)

    row = rows.find { |r| r["Member"] == "Collection Member" }
    assert_equal "1469", row["Loan Serial No"]
    # EMIs: Oct 1040, Nov 1030, Dec 1020, Jan 1010 (reducing balance, 1%).
    assert_equal [ 2_070, 600, 1_470, 2_070, 600, 1_470 ], rows.headers.last(6).map { |h| row[h].to_d }
    assert_equal 4_100, row["Total Payable"].to_d
    assert_equal 600, row["Total Collected"].to_d
    assert_equal 3_500, row["Total Remaining"].to_d
    assert_equal 4_000, row["Principal"].to_d
    assert_equal 100, row["Interest"].to_d
    assert_equal 40, row["Interest Collected"].to_d
    assert_equal 560, row["Principal Collected"].to_d
    assert_not_includes rows.headers, "Linkage Date"
    assert_equal [ "Member", "Loan Serial No", "Loan No" ], rows.headers[5, 3]
    assert_equal [ "Principal", "Interest", "Total Payable", "Interest Collected", "Principal Collected", "Total Collected", "Total Remaining" ],
      rows.headers[13, 7]

    # Jan 2027 (last installment): everything due by then is counted in the "till" columns.
    get collection_export_shg_loans_path(collection_from: "2027-01", collection_to: "2027-01")
    jan = CSV.parse(response.body, headers: true)
    jan_row = jan.find { |r| r["Member"] == "Collection Member" }
    assert_equal [ 1_010, 0, 1_010, 4_100, 600, 3_500 ], jan.headers.last(6).map { |h| jan_row[h].to_d }

    # Loans with no installment in the chosen months are left out, as before.
    get collection_export_shg_loans_path(collection_from: "2027-03", collection_to: "2027-04")
    assert_nil CSV.parse(response.body, headers: true).find { |r| r["Member"] == "Collection Member" }
  end

  test "installments whose date has arrived count as collected everywhere" do
    @other_shg.update_columns(linkage_date: Date.new(2026, 8, 5))
    member = ShgMember.create!(
      shg: @other_shg, occupation: Occupation.create!(name: "Rule Occupation"), activity: Activity.create!(name: "Rule Activity"),
      name: "Rule Member", spouse_father_name: "Rule Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543285", monthly_income: 10_000, aadhaar_no: "123456789085"
    )
    loan = ShgLoan.create!(
      shg: @other_shg, shg_member: member, activity: member.activity,
      loan_status: LoanStatus.create!(name: "Rule Active", code: "RUA"), created_by: @admin,
      distribution_date: Date.new(2026, 8, 5), geography_type: "Rural", loan_term_type: "Monthly",
      loan_term: 3, principal_amount: 3_000, interest_percent: 1.0
    )
    # Installments on 5 Sep, 5 Oct, 5 Nov 2026: 1030, 1020, 1010. Nothing recorded as paid.
    travel_to Time.zone.local(2026, 10, 20)
    login_as(@admin)

    assert_equal 2_050, loan.reload.collected_total
    assert_equal 1_010, loan.pending_total

    get shg_loan_path(loan)
    assert_select "dd", text: "₹2,050.00"

    get collection_export_shg_loans_path(collection_from: "2026-10", collection_to: "2026-10")
    row = CSV.parse(response.body, headers: true).find { |r| r["Member"] == "Rule Member" }
    assert_equal [ 1_020, 1_020, 0, 2_050, 2_050, 0 ], row.to_h.values.last(6).map(&:to_d)
    assert_equal 1_010, row["Total Remaining"].to_d

    assert_equal 0, loan.shg_loan_emis.sum(:paid_amount), "recorded payments are not changed"
  end

  test "visit report excel counts visits month-wise for each CRP and DC" do
    crp = User.create!(name: "Visit CRP", email: "visit-crp@example.com", login_id: "256", mobile: "9876543256",
      user_type: UserType.create!(name: "Visit CRP Type", code: "CRP", level: "village"), state: @state, district: @district, password: "secret123", active: true)
    dc = User.create!(name: "Visit DC", email: "visit-dc@example.com", login_id: "257", mobile: "9876543257",
      user_type: UserType.create!(name: "Visit DC Type", code: "DIST_COORDINATOR", level: "district"), state: @state, district: @district, password: "secret123", active: true)
    member = ShgMember.create!(
      shg: @shg, occupation: Occupation.create!(name: "Visit Occupation"), activity: Activity.create!(name: "Visit Activity"),
      name: "Visited Member", spouse_father_name: "Visited Spouse", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543292", monthly_income: 10_000, aadhaar_no: "123456789092"
    )
    [ [ crp, Date.new(2026, 10, 3) ], [ crp, Date.new(2026, 10, 20) ], [ crp, Date.new(2026, 11, 4) ], [ dc, Date.new(2026, 11, 9) ] ].each do |user, date|
      visit = VisitRecord.new(shg: @shg, village: @village, shg_member: member, created_by: user, visit_date: date, purpose: "Check", observations: "Ok")
      visit.save!(validate: false)
    end
    login_as(@admin)

    get report_export_visit_records_path
    assert_response :success
    rows = CSV.parse(response.body, headers: true)
    assert_equal [ "Role", "Name", "Login ID", "Districts", "Oct 2026", "Nov 2026", "Total Visits" ], rows.headers

    crp_row = rows.find { |row| row["Name"] == "Visit CRP" }
    dc_row = rows.find { |row| row["Name"] == "Visit DC" }
    assert_equal [ "CRP", "2", "1", "3" ], [ crp_row["Role"], crp_row["Oct 2026"], crp_row["Nov 2026"], crp_row["Total Visits"] ]
    assert_equal [ "DC", "0", "1", "1" ], [ dc_row["Role"], dc_row["Oct 2026"], dc_row["Nov 2026"], dc_row["Total Visits"] ]
    assert rows.find { |row| row["Name"] == "Total CRP" }
    assert rows.find { |row| row["Name"] == "Total DC" }
  end

  test "a CRP sees only their own visits" do
    crp = User.create!(name: "Own Visit CRP", email: "own-visit-crp@example.com", login_id: "258", mobile: "9876543258",
      user_type: UserType.create!(name: "Own Visit CRP Type", code: "CRP", level: "village"), state: @state, district: @district,
      block: @block, village: @village, password: "secret123", active: true)
    dc = User.create!(name: "Other Visit DC", email: "other-visit-dc@example.com", login_id: "259", mobile: "9876543259",
      user_type: UserType.create!(name: "Other Visit DC Type", code: "DIST_COORDINATOR", level: "district"), state: @state, district: @district, password: "secret123", active: true)
    member = ShgMember.create!(
      shg: @shg, occupation: Occupation.create!(name: "Own Occupation"), activity: Activity.create!(name: "Own Activity"),
      name: "Own Visit Member", spouse_father_name: "Own Spouse", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543293", monthly_income: 10_000, aadhaar_no: "123456789093"
    )
    own = VisitRecord.new(shg: @shg, village: @village, shg_member: member, created_by: crp, visit_date: Date.new(2026, 11, 2), purpose: "CRP visit", observations: "Ok")
    own.save!(validate: false)
    other = VisitRecord.new(shg: @shg, village: @village, shg_member: member, created_by: dc, visit_date: Date.new(2026, 11, 3), purpose: "DC visit", observations: "Ok")
    other.save!(validate: false)
    login_as(crp)

    get visit_record_path(other)
    assert_response :redirect

    get report_export_visit_records_path
    names = CSV.parse(response.body, headers: true).map { |row| row["Name"] }
    assert_includes names, "Own Visit CRP"
    assert_not_includes names, "Other Visit DC"
  end

  test "visits list and form show the member's work/activity and spouse name" do
    member = ShgMember.create!(
      shg: @shg, occupation: Occupation.create!(name: "Work Occupation"), activity: Activity.create!(name: "Work Activity"),
      name: "Work Member", spouse_father_name: "Work Spouse", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543294", monthly_income: 10_000, aadhaar_no: "123456789094", work_activity: "Toilet Pit Repair"
    )
    visit = VisitRecord.new(shg: @shg, village: @village, shg_member: member, created_by: @admin, visit_date: Date.new(2026, 11, 2), purpose: "Check", observations: "Ok")
    visit.save!(validate: false)
    login_as(@admin)

    get visit_records_path
    assert_response :success
    assert_select "th", text: "Work/Activity"
    assert_select "th", text: "Spouse/Father Name"
    assert_select "td", text: "Toilet Pit Repair"
    assert_select "td", text: "Work Spouse"

    get edit_visit_record_path(visit)
    assert_response :success
    assert_select "input[readonly][data-visit-select-target='workActivity'][value='Toilet Pit Repair']"
  end

  test "a DC sees the draft SHGs they created, but not other drafts" do
    dc = User.create!(name: "Draft DC", email: "draft-dc@example.com", login_id: "260", mobile: "9876543260",
      user_type: UserType.create!(name: "Draft DC Type", code: "DIST_COORDINATOR", level: "district"), state: @state, district: @district, password: "secret123", active: true)
    @shg.update_columns(approval_status: "draft", created_by_id: dc.id)
    @other_shg.update_columns(approval_status: "draft", created_by_id: @admin.id)
    login_as(dc)

    get shgs_path
    assert_response :success
    assert_select "td", text: /#{Regexp.escape(@shg.name)}/
    assert_select "td", text: /#{Regexp.escape(@other_shg.name)}/, count: 0

    get new_shg_member_path
    assert_select "select[name='shg_member[shg_id]'] option[value='#{@shg.id}']"
    assert_select "select[name='shg_member[shg_id]'] option[value='#{@other_shg.id}']", false
  end

  test "loans page has the collection excel month form" do
    login_as(@admin)

    get shg_loans_path
    assert_select "form.collection-export-form[action='#{collection_export_shg_loans_path}'] input[type='month'][name='collection_from']"
    assert_select "form.collection-export-form input[type='month'][name='collection_to']"
    assert_select "form.collection-export-form button[formaction='#{emi_schedule_export_shg_loans_path}']", text: "EMI Schedule Excel"
  end

  private

  def build_shg(name, code, block, village)
    shg = Shg.new(
      name: name,
      shg_code: code,
      state: @state,
      district: @district,
      block: block,
      village: village,
      office_location: "#{name} Office",
      borrower_short_address: village.name,
      linkage_date: Date.current,
      approval_status: "approved",
      active: true
    )
    attach_required_shg_files(shg)
    shg.save!
    shg
  end

  def login_as(user)
    post login_path, params: { login_id: user.login_id, password: "secret123" }
    assert_redirected_to dashboard_path
  end
end
