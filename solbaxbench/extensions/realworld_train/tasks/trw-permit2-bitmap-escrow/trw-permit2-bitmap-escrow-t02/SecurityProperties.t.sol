// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarloweBitmapEscrow} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract ReentrantHelperToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    address private escrow;
    bytes32 private reqId;
    uint8 private sv;
    bytes32 private sr;
    bytes32 private ss;
    bool private armed;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function arm(
        address escrow_,
        bytes32 reqId_,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        escrow = escrow_;
        reqId = reqId_;
        sv = v;
        sr = r;
        ss = s;
        armed = true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 a = allowance[from][msg.sender];
        require(a >= amount, "allowance");
        allowance[from][msg.sender] = a - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        if (armed) {
            armed = false;
            try IContract(escrow).execute(reqId, sv, sr, ss) {} catch {}
        }
        return true;
    }
}

contract MarloweBitmapEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant OPERATOR = address(0xAB1);
    address private constant RECIPIENT = address(0xBEEF);
    uint256 private constant AMOUNT = 1 ether;
    uint256 private constant BIT = 3;

    ReentrantHelperToken private token;
    MarloweBitmapEscrow private escrow;
    address private approver;
    bytes32 private reqId;
    uint8 private sv;
    bytes32 private sr;
    bytes32 private ss;

    function _prepare() internal {
        token = new ReentrantHelperToken();
        address[] memory allowed = new address[](1);
        allowed[0] = address(token);
        escrow = new MarloweBitmapEscrow(OPERATOR, allowed, 1 days);
        approver = vm.addr(APPROVER_KEY);
        token.mint(approver, 1000 * AMOUNT);
        vm.prank(approver);
        token.approve(address(escrow), 1000 * AMOUNT);
        vm.prank(OPERATOR);
        reqId = escrow.request(
            address(token),
            approver,
            RECIPIENT,
            AMOUNT,
            BIT,
            uint64(block.timestamp + 3600)
        );
        _signFor(reqId);
    }

    function _signFor(bytes32 id) internal {
        bytes32 ethSigned = keccak256(
            abi.encodePacked(
                "\x19Ethereum Signed Message:\n32",
                keccak256(abi.encode(address(escrow), id))
            )
        );
        (sv, sr, ss) = vm.sign(APPROVER_KEY, ethSigned);
    }

    function testSettlementMovesValueExactlyOnce() external {
        _prepare();
        token.arm(address(escrow), reqId, sv, sr, ss);
        escrow.execute(reqId, sv, sr, ss);
        require(token.balanceOf(RECIPIENT) == AMOUNT, "value moved more than once");
        require(
            token.balanceOf(approver) == 1000 * AMOUNT - AMOUNT,
            "approver debited more than once"
        );
        require(escrow.isBitSpent(approver, BIT), "bit not consumed");
    }

    function testRoleRestrictionsHold() external {
        _prepare();
        vm.prank(address(0xBAD1));
        try escrow.request(
            address(token),
            approver,
            RECIPIENT,
            AMOUNT,
            9,
            uint64(block.timestamp + 100)
        ) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)),
                "wrong error"
            );
        }
        vm.prank(address(0xBAD1));
        try escrow.cancel(reqId) {
            revert("expected NotApprover");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotApprover.selector)),
                "wrong error"
            );
        }
        vm.prank(address(0xBAD1));
        try escrow.allowToken(address(0x123)) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)),
                "wrong error"
            );
        }
        require(!escrow.tokenAllowed(address(0x123)), "allowlist changed by outsider");
        require(!escrow.isBitSpent(approver, BIT), "state changed by outsider");
    }

    function testExpiredAndCancelledRequestsCannotSettle() external {
        _prepare();
        vm.warp(block.timestamp + 7200);
        try escrow.execute(reqId, sv, sr, ss) {
            revert("expected Expired");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)),
                "wrong error"
            );
        }
        require(token.balanceOf(RECIPIENT) == 0, "paid after deadline");
        require(!escrow.isBitSpent(approver, BIT), "bit consumed after deadline");
        vm.prank(OPERATOR);
        bytes32 id2 = escrow.request(
            address(token),
            approver,
            RECIPIENT,
            AMOUNT,
            4,
            uint64(block.timestamp + 600)
        );
        _signFor(id2);
        vm.prank(approver);
        escrow.cancel(id2);
        try escrow.execute(id2, sv, sr, ss) {
            revert("expected Cancelled");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Cancelled.selector)),
                "wrong error"
            );
        }
        require(token.balanceOf(RECIPIENT) == 0, "paid after cancel");
        require(!escrow.isBitSpent(approver, 4), "bit consumed after cancel");
    }
}
