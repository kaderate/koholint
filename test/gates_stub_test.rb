require_relative 'test_helper'
require_relative '../tools/gates/stub'

class GatesStubTest < Minitest::Test
  REMOTE = '- person-161-0-t111: talk to person (type 111) in place 161-0, 10 moves away, Link holds other items than at the last talk'
  DOWN = '- exit-down: leave by the down side (open border cells (7,0) (7,4))'
  BACK = '- exit-right: leave by the right side (open border cells (2,9)), the way back to place 172-10 you came in by (assumed, never crossed)'

  def pick(*lines) = Gates::Stub.new.objective(['Candidate objectives (give one id in candidate):', *lines].join("\n"))

  def test_an_untried_exit_here_comes_before_a_person_elsewhere
    assert_equal({ 'candidate' => 'exit-down' }, pick(DOWN, BACK, REMOTE))
  end

  def test_the_way_back_is_not_an_untried_exit
    assert_equal({ 'candidate' => 'person-161-0-t111' }, pick(BACK, REMOTE))
  end

  def test_a_person_here_still_comes_before_an_exit
    assert_equal({ 'candidate' => 'examine-3-2' }, pick('- examine-3-2: examine the unidentified thing (type 58) at (3,2), never tried; Link holds other items than when it was seen', DOWN))
  end

  def test_a_souvenir_comes_first
    assert_equal({ 'candidate' => 'souvenir-162-14-t64' }, pick(DOWN, REMOTE, '- souvenir-162-14-t64: bring the champignon to person (type 64)'))
  end

  def test_an_exit_alone_is_left_to_the_new_place_objective
    assert_equal 'new_place', pick(DOWN).dig('predicate', 'kind')
  end
end
