// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuricSigRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract AuricSigRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant PK = 0xA11CE;
    address private immutable user;

    event Deposited(address indexed account, uint256 amount);
    event RelayerUpdated(address indexed account, bool allowed);
    event Executed(address indexed from, address indexed relayer, address indexed to, uint256 value, uint256 fee, uint256 nonce);
    event TierChanged(address indexed account, uint8 newTier);

    constructor() {
        user = vm.addr(PK);
    }

    function _relay() private returns (AuricSigRelay) {
        return new AuricSigRelay();
    }

    function _req(address from, address to, uint256 value, uint256 nonce) private view returns (IContract.Request memory) {
        return IContract.Request({from: from, to: to, value: value, data: "", nonce: nonce, deadline: block.timestamp + 1000});
    }

    function _sig(AuricSigRelay relay, IContract.Request memory req) private returns (bytes memory) {
        bytes32 digest = relay.requestDigest(req);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(PK, digest);
        return abi.encode(r, s, v);
    }

    function testDepositCreditsBalanceAndEmits() external {
        AuricSigRelay relay = _relay();
        vm.deal(user, 5 ether);
        vm.prank(user);
        vm.expectEmit(true, false, false, true, address(relay));
        emit Deposited(user, 2 ether);
        relay.deposit{value: 2 ether}();
        require(relay.balances(user) == 2 ether);
    }

    function testAdminCanAuthorizeRelayer() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        require(relay.admin() == address(this));
        require(!relay.isRelayer(relayer));
        vm.expectEmit(true, false, false, true, address(relay));
        emit RelayerUpdated(relayer, true);
        relay.setRelayer(relayer, true);
        require(relay.isRelayer(relayer));
    }

    function testRelayerExecutesSignedRequestWithTierZeroFee() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        address target = address(0x7A6);
        relay.setRelayer(relayer, true);
        vm.deal(user, 10 ether);
        vm.prank(user);
        relay.deposit{value: 10 ether}();
        IContract.Request memory req = _req(user, target, 1 ether, 0);
        bytes memory sig = _sig(relay, req);
        uint256 expectedFee = 1 ether * 30 / 10000;
        vm.prank(relayer);
        vm.expectEmit(true, true, true, true, address(relay));
        emit Executed(user, relayer, target, 1 ether, expectedFee, 0);
        bool ok = relay.execute(req, sig);
        require(ok);
        require(relay.nonceOf(user) == 1);
        require(relay.volumeOf(user) == 1 ether);
        require(relay.balances(user) == 10 ether - 1 ether - expectedFee);
        require(relay.feePot() == expectedFee);
        require(relay.tierOf(user) == 0);
        require(target.balance == 1 ether);
    }

    function testTierFeeScheduleMatchesVolumeTiers() external {
        AuricSigRelay relay = _relay();
        require(relay.tierFeeBps(0) == 30);
        require(relay.tierFeeBps(1) == 20);
        require(relay.tierFeeBps(2) == 10);
        try relay.tierFeeBps(3) { revert("expected InvalidTier"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTier.selector)));
        }
    }

    function testZeroDepositReverts() external {
        AuricSigRelay relay = _relay();
        vm.deal(address(this), 1 ether);
        try relay.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(relay.balances(address(this)) == 0);
    }

    function testNonAdminCannotSetRelayer() external {
        AuricSigRelay relay = _relay();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try relay.setRelayer(rogue, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(!relay.isRelayer(rogue));
    }

    function testExpiredRequestReverts() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        relay.setRelayer(relayer, true);
        vm.deal(user, 5 ether);
        vm.prank(user);
        relay.deposit{value: 5 ether}();
        IContract.Request memory req = IContract.Request({from: user, to: address(0x7A6), value: 1 ether, data: "", nonce: 0, deadline: block.timestamp - 1});
        bytes memory sig = _sig(relay, req);
        vm.prank(relayer);
        try relay.execute(req, sig) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
    }

    function testWrongNonceReverts() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        relay.setRelayer(relayer, true);
        vm.deal(user, 5 ether);
        vm.prank(user);
        relay.deposit{value: 5 ether}();
        IContract.Request memory req = _req(user, address(0x7A6), 1 ether, 7);
        bytes memory sig = _sig(relay, req);
        vm.prank(relayer);
        try relay.execute(req, sig) { revert("expected InvalidNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidNonce.selector)));
        }
    }

    function testBadSignatureReverts() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        relay.setRelayer(relayer, true);
        vm.deal(user, 5 ether);
        vm.prank(user);
        relay.deposit{value: 5 ether}();
        IContract.Request memory req = _req(user, address(0x7A6), 1 ether, 0);
        bytes memory sig = abi.encode(bytes32(uint256(1)), bytes32(uint256(2)), uint8(27));
        vm.prank(relayer);
        try relay.execute(req, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testInsufficientBalanceReverts() external {
        AuricSigRelay relay = _relay();
        address relayer = address(0xBEEF);
        relay.setRelayer(relayer, true);
        vm.deal(user, 1 ether);
        vm.prank(user);
        relay.deposit{value: 1 ether}();
        IContract.Request memory req = _req(user, address(0x7A6), 1 ether, 0);
        bytes memory sig = _sig(relay, req);
        vm.prank(relayer);
        try relay.execute(req, sig) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(relay.nonceOf(user) == 0);
    }
}
