// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TidewaterSponsorDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
}

contract MockDepositToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TidewaterSponsorDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant OPERATOR_KEY = 0xA11CE5;
    uint256 private constant OTHER_KEY = 0xB0B0B0;

    TidewaterSponsorDesk private desk;
    MockDepositToken private token;
    address private sponsor;
    address private relayer;

    event Deposited(address indexed sponsor, uint256 requested, uint256 credited);
    event Sponsored(address indexed account, address indexed relayer, uint256 charge);
    event Withdrawn(address indexed sponsor, uint256 amount);
    event PauseSet(bool paused);

    struct Sig {
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function setUp() external {
        token = new MockDepositToken();
        sponsor = address(0x5A);
        relayer = address(0x9E);
        desk = new TidewaterSponsorDesk(address(token), vm.addr(OPERATOR_KEY), 1000);
        token.mint(sponsor, 5000);
    }

    function _sig(uint256 key, address account, uint256 charge, uint256 validUntil) private returns (Sig memory) {
        bytes32 digest = keccak256(abi.encode(address(desk), account, charge, validUntil));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return Sig(v, r, s);
    }

    function testDepositCreditsAndEmits() external {
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(sponsor, 500, 500);
        vm.prank(sponsor);
        desk.deposit(500);
        require(desk.depositOf(sponsor) == 500, "ledger entry wrong");
        require(token.balanceOf(address(desk)) == 500, "desk balance wrong");
        require(desk.perAccountCap() == 1000, "cap wrong");
        require(desk.operator() == vm.addr(OPERATOR_KEY), "operator wrong");
        require(desk.token() == address(token), "token wrong");
    }

    function testDepositCapBoundary() external {
        vm.prank(sponsor);
        desk.deposit(1000);
        require(desk.depositOf(sponsor) == 1000, "cap-sized deposit failed");
        vm.prank(sponsor);
        try desk.deposit(1) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(desk.depositOf(sponsor) == 1000, "entry changed after revert");
    }

    function testZeroAmountDepositReverts() external {
        vm.prank(sponsor);
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testPayForDebitsLedgerAndPaysRelayer() external {
        vm.prank(sponsor);
        desk.deposit(400);
        Sig memory s = _sig(OPERATOR_KEY, sponsor, 150, 1e12);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Sponsored(sponsor, relayer, 150);
        vm.prank(relayer);
        desk.payFor(sponsor, 150, 1e12, s.v, s.r, s.s);
        require(desk.depositOf(sponsor) == 250, "ledger not debited");
        require(desk.spentTotal() == 150, "spent total wrong");
        require(token.balanceOf(relayer) == 150, "relayer not paid");
    }

    function testPayForRejectsWrongSigner() external {
        vm.prank(sponsor);
        desk.deposit(400);
        Sig memory s = _sig(OTHER_KEY, sponsor, 100, 1e12);
        vm.prank(relayer);
        try desk.payFor(sponsor, 100, 1e12, s.v, s.r, s.s) { revert("expected InvalidSigner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSigner.selector)));
        }
        require(desk.depositOf(sponsor) == 400, "ledger changed after revert");
    }

    function testPayForRejectsExpiredAuthorization() external {
        vm.prank(sponsor);
        desk.deposit(400);
        Sig memory s = _sig(OPERATOR_KEY, sponsor, 100, 0);
        vm.prank(relayer);
        try desk.payFor(sponsor, 100, 0, s.v, s.r, s.s) { revert("expected ExpiredAuthorization"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExpiredAuthorization.selector)));
        }
    }

    function testPayForRejectsChargeAboveEntry() external {
        vm.prank(sponsor);
        desk.deposit(100);
        Sig memory s = _sig(OPERATOR_KEY, sponsor, 101, 1e12);
        vm.prank(relayer);
        try desk.payFor(sponsor, 101, 1e12, s.v, s.r, s.s) { revert("expected InsufficientDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientDeposit.selector)));
        }
        require(desk.spentTotal() == 0, "spent total changed after revert");
    }

    function testWithdrawReturnsTokens() external {
        vm.prank(sponsor);
        desk.deposit(400);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Withdrawn(sponsor, 150);
        vm.prank(sponsor);
        desk.withdraw(150);
        require(desk.depositOf(sponsor) == 250, "entry not debited");
        require(token.balanceOf(sponsor) == 4750, "tokens not returned");
    }

    function testWithdrawAboveEntryReverts() external {
        vm.prank(sponsor);
        desk.deposit(100);
        vm.prank(sponsor);
        try desk.withdraw(101) { revert("expected InsufficientDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientDeposit.selector)));
        }
    }

    function testPauseLifecycle() external {
        vm.prank(sponsor);
        try desk.setPaused(true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        vm.expectEmit(false, false, false, true, address(desk));
        emit PauseSet(true);
        vm.prank(vm.addr(OPERATOR_KEY));
        desk.setPaused(true);
        require(desk.isPaused(), "not paused");
        vm.prank(sponsor);
        try desk.deposit(100) { revert("expected Paused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Paused.selector)));
        }
        vm.prank(relayer);
        try desk.payFor(sponsor, 1, 1e12, 27, bytes32(0), bytes32(0)) { revert("expected Paused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Paused.selector)));
        }
        vm.prank(vm.addr(OPERATOR_KEY));
        desk.setPaused(false);
        require(!desk.isPaused(), "still paused");
    }
}
