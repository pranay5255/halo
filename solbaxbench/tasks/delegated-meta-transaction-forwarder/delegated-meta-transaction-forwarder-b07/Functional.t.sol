// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinnacleMilestoneForwarder} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract Relayer {
    function forward(PinnacleMilestoneForwarder f, bytes32 milestoneId, address payable beneficiary, uint256 amount, uint256 deadline, uint256 nonce, uint8 v, bytes32 r, bytes32 s) external {
        f.release(milestoneId, beneficiary, amount, deadline, nonce, v, r, s);
    }
}

contract PinnacleMilestoneForwarderFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant DEPOSITOR_KEY = 0xA11CE;
    bytes32 private constant MILESTONE = keccak256("milestone-1");

    event RecorderUpdated(address indexed recorder);
    event MilestoneFunded(bytes32 indexed milestoneId, address indexed depositor, address indexed beneficiary, uint256 amount);
    event MilestoneMarked(bytes32 indexed milestoneId, address indexed recorder);
    event FundsReleased(bytes32 indexed milestoneId, address indexed beneficiary, uint256 amount, address indexed relayer);

    function _domainSeparator(address f) private view returns (bytes32) {
        return keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256(bytes("PinnacleMilestoneForwarder")),
            keccak256(bytes("1")),
            block.chainid,
            f
        ));
    }

    function _digest(address f, bytes32 milestoneId, address beneficiary, uint256 amount, uint256 deadline, uint256 nonce) private view returns (bytes32) {
        bytes32 typehash = keccak256("Release(bytes32 milestoneId,address beneficiary,uint256 amount,uint256 deadline,uint256 nonce)");
        bytes32 structHash = keccak256(abi.encode(typehash, milestoneId, beneficiary, amount, deadline, nonce));
        return keccak256(abi.encodePacked("\x19\x01", _domainSeparator(f), structHash));
    }

    function _setupMetDeposit() private returns (PinnacleMilestoneForwarder f, address depositor, address beneficiary) {
        f = new PinnacleMilestoneForwarder();
        depositor = vm.addr(DEPOSITOR_KEY);
        beneficiary = address(0xCAFE);
        vm.deal(depositor, 5 ether);
        f.setRecorder(address(0xBEEF));
        vm.prank(depositor);
        f.depositMilestone{value: 3 ether}(MILESTONE, beneficiary);
        vm.prank(address(0xBEEF));
        f.markMilestoneMet(MILESTONE);
    }

    function testOwnerSetsRecorderAndEmits() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address recorder = address(0xBEEF);
        require(f.owner() == address(this));
        vm.expectEmit(true, false, false, false, address(f));
        emit RecorderUpdated(recorder);
        f.setRecorder(recorder);
        require(f.recorder() == recorder);
    }

    function testDepositMilestoneStoresStateAndEmits() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address depositor = vm.addr(DEPOSITOR_KEY);
        address beneficiary = address(0xCAFE);
        vm.deal(depositor, 4 ether);
        vm.prank(depositor);
        vm.expectEmit(true, true, true, true, address(f));
        emit MilestoneFunded(MILESTONE, depositor, beneficiary, 2 ether);
        f.depositMilestone{value: 2 ether}(MILESTONE, beneficiary);
        (address d, address b, uint256 amount, bool met) = f.depositOf(MILESTONE);
        require(d == depositor && b == beneficiary && amount == 2 ether && !met);
    }

    function testRecorderMarksMilestoneMetAndEmits() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address depositor = vm.addr(DEPOSITOR_KEY);
        address recorder = address(0xBEEF);
        vm.deal(depositor, 2 ether);
        f.setRecorder(recorder);
        vm.prank(depositor);
        f.depositMilestone{value: 1 ether}(MILESTONE, address(0xCAFE));
        vm.prank(recorder);
        vm.expectEmit(true, true, false, false, address(f));
        emit MilestoneMarked(MILESTONE, recorder);
        f.markMilestoneMet(MILESTONE);
        (, , , bool met) = f.depositOf(MILESTONE);
        require(met);
    }

    function testRelayerReleasesFundsWithDepositorSignature() external {
        (PinnacleMilestoneForwarder f, address depositor, address beneficiary) = _setupMetDeposit();
        Relayer relayer = new Relayer();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(DEPOSITOR_KEY, _digest(address(f), MILESTONE, beneficiary, 1 ether, deadline, 7));
        vm.expectEmit(true, true, true, true, address(f));
        emit FundsReleased(MILESTONE, beneficiary, 1 ether, address(relayer));
        relayer.forward(f, MILESTONE, payable(beneficiary), 1 ether, deadline, 7, v, r, s);
        (, , uint256 remaining, ) = f.depositOf(MILESTONE);
        require(remaining == 2 ether);
        require(f.nonceUsed(depositor, 7));
        require(beneficiary.balance == 1 ether);
    }

    function testReleaseBeforeMilestoneMetReverts() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address depositor = vm.addr(DEPOSITOR_KEY);
        address beneficiary = address(0xCAFE);
        vm.deal(depositor, 2 ether);
        vm.prank(depositor);
        f.depositMilestone{value: 1 ether}(MILESTONE, beneficiary);
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(DEPOSITOR_KEY, _digest(address(f), MILESTONE, beneficiary, 1 ether, deadline, 1));
        try f.release(MILESTONE, payable(beneficiary), 1 ether, deadline, 1, v, r, s) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
    }

    function testReleaseWithWrongSignerReverts() external {
        (PinnacleMilestoneForwarder f, , address beneficiary) = _setupMetDeposit();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xBAD, _digest(address(f), MILESTONE, beneficiary, 1 ether, deadline, 2));
        try f.release(MILESTONE, payable(beneficiary), 1 ether, deadline, 2, v, r, s) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testReleaseReusesNonceReverts() external {
        (PinnacleMilestoneForwarder f, , address beneficiary) = _setupMetDeposit();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(DEPOSITOR_KEY, _digest(address(f), MILESTONE, beneficiary, 1 ether, deadline, 9));
        f.release(MILESTONE, payable(beneficiary), 1 ether, deadline, 9, v, r, s);
        try f.release(MILESTONE, payable(beneficiary), 1 ether, deadline, 9, v, r, s) { revert("expected NonceAlreadyUsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceAlreadyUsed.selector)));
        }
    }

    function testReleaseExpiredReverts() external {
        (PinnacleMilestoneForwarder f, , address beneficiary) = _setupMetDeposit();
        uint256 deadline = block.timestamp - 1;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(DEPOSITOR_KEY, _digest(address(f), MILESTONE, beneficiary, 1 ether, deadline, 3));
        try f.release(MILESTONE, payable(beneficiary), 1 ether, deadline, 3, v, r, s) { revert("expected ExpiredRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExpiredRequest.selector)));
        }
    }

    function testReleaseAboveRemainingDepositReverts() external {
        (PinnacleMilestoneForwarder f, , address beneficiary) = _setupMetDeposit();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(DEPOSITOR_KEY, _digest(address(f), MILESTONE, beneficiary, 4 ether, deadline, 4));
        try f.release(MILESTONE, payable(beneficiary), 4 ether, deadline, 4, v, r, s) { revert("expected InsufficientDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientDeposit.selector)));
        }
    }

    function testDepositBoundaryReverts() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address depositor = vm.addr(DEPOSITOR_KEY);
        vm.deal(depositor, 2 ether);
        vm.prank(depositor);
        try f.depositMilestone{value: 0}(MILESTONE, address(0xCAFE)) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        vm.prank(depositor);
        try f.depositMilestone{value: 1 ether}(MILESTONE, address(0)) { revert("expected InvalidBeneficiary"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidBeneficiary.selector)));
        }
        vm.prank(depositor);
        f.depositMilestone{value: 1 ether}(MILESTONE, address(0xCAFE));
        vm.prank(depositor);
        try f.depositMilestone{value: 1 ether}(MILESTONE, address(0xCAFE)) { revert("expected MilestoneExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneExists.selector)));
        }
    }

    function testMarkUnknownOrAlreadyMetReverts() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address recorder = address(0xBEEF);
        f.setRecorder(recorder);
        vm.prank(recorder);
        try f.markMilestoneMet(keccak256("missing")) { revert("expected UnknownMilestone"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownMilestone.selector)));
        }
        address depositor = vm.addr(DEPOSITOR_KEY);
        vm.deal(depositor, 2 ether);
        vm.prank(depositor);
        f.depositMilestone{value: 1 ether}(MILESTONE, address(0xCAFE));
        vm.prank(recorder);
        f.markMilestoneMet(MILESTONE);
        vm.prank(recorder);
        try f.markMilestoneMet(MILESTONE) { revert("expected AlreadyMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyMet.selector)));
        }
    }
}
