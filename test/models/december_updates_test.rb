require "test_helper"

class DecemberUpdatesTest < ActiveSupport::TestCase
  setup do
    @shg = shgs(:one)
    @shg.update_columns(active: true, approval_status: "pending_dc", linkage_date: Date.new(2026, 9, 10))
    @member = ShgMember.create!(
      shg: @shg, occupation: occupations(:one), activity: activities(:one), name: "December Member",
      spouse_father_name: "December Spouse", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543291", monthly_income: 10_000, aadhaar_no: "123456789091"
    )
  end

  test "a member cannot get a second active loan" do
    new_loan.save!
    duplicate = new_loan

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:shg_member], "already has an active loan"

    duplicate.active = false
    assert duplicate.valid?, duplicate.errors.full_messages.to_sentence
  end

  test "DC approval opens only after the record's month closes" do
    travel_to Time.zone.local(2026, 12, 8)

    @shg.linkage_date = Date.new(2026, 12, 2)
    assert_not @shg.dc_approval_month_closed?
    assert_equal Date.new(2027, 1, 1), @shg.dc_approval_opens_on

    @shg.linkage_date = Date.new(2026, 11, 30)
    assert @shg.dc_approval_month_closed?

    visit = VisitRecord.new(visit_date: Date.new(2026, 12, 5))
    assert_not visit.dc_approval_month_closed?
    visit.visit_date = Date.new(2026, 11, 5)
    assert visit.dc_approval_month_closed?
  end

  test "a visit captures the member's spouse/father name" do
    visit = VisitRecord.new(shg: @shg, village: @shg.village, shg_member: @member, visit_date: Date.current, purpose: "Check", observations: "Ok")
    visit.valid?
    assert_equal "December Spouse", visit.spouse_father_name

    visit.spouse_father_name = "Typed Name"
    visit.valid?
    assert_equal "Typed Name", visit.spouse_father_name
  end

  private

  def new_loan
    ShgLoan.new(
      shg: @shg, shg_member: @member, product: products(:one), activity: activities(:one),
      loan_status: loan_statuses(:one), created_by: users(:one), distribution_date: Date.new(2026, 9, 10),
      geography_type: "Rural", loan_term_type: "Monthly", loan_term: 3, principal_amount: 3_000, interest_percent: 1.0
    )
  end
end
