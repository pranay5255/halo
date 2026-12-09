// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarloweBitmapEscrow} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function warp(uint256 timestamp) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 a = allowance[from][msg.sender];
        require(a >= amount, "allowance");
        if (a != type(uint256).max) {
            allowance[from][msg.sender] = a - amount;
        }
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MarloweBitmapEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant OPERATOR = address(0xAB1);
    address private constant RECIPIENT = address(0xBEEF);
    uint256 private constant AMOUNT = 1 ether;

    MockToken private token;
    MarloweBitmapEscrow private escrow;
    address private approver;
    uint8 private sv;
    bytes32 private sr;
    bytes32 private ss;

    function _deploy() internal {
        token = new MockToken();
        address[] memory allowed = new address[](1);
        allowed[0] = address(token);
        escrow = new MarloweBitmapEscrow(OPERATOR, allowed, 1 days);
        approver = vm.addr(APPROVER_KEY);
        token.mint(approver, 1000 ether);
        vm.prank(approver);
        token.approve(address(escrow), type(uint256).max);
    }

    function _makeRequest(uint256 bit, uint64 secondsAhead) internal returns (bytes32 id) {
        vm.prank(OPERATOR);
        id = escrow.request(
            address(token),
            approver,
            RECIPIENT,
            AMOUNT,
            bit,
            uint64(block.timestamp + secondsAhead)
        );
    }

    function _signWith(uint256 key, bytes32 id) internal {
        bytes32 ethSigned = keccak256(
            abi.encodePacked(
                "\x19Ethereum Signed Message:\n32",
                keccak256(abi.encode(address(escrow), id))
            )
        );
        (sv, sr, ss) = vm.sign(key, ethSigned);
    }

    function _filledOf(bytes32 id) internal returns (uint256 filled) {
        (, , , , , , filled, ) = escrow.getRequest(id);
    }

    function _pendingMatchesA(bytes32 id, uint64 dl)
        internal
        returns (address t, address a, uint64 ddl)
    {
        (t, a, , , , ddl, , ) = escrow.getRequest(id);
        dl;
    }

    function _pendingMatchesB(bytes32 id)
        internal
        returns (address r, uint256 amt, uint256 bit, uint256 filled, bool canc)
    {
        (, , r, amt, bit, , filled, canc) = escrow.getRequest(id);
    }

    function testConstructorExposesConfiguration() external {
        _deploy();
        require(escrow.operator() == OPERATOR, "operator mismatch");
        require(escrow.maxWindow() == 1 days, "window mismatch");
        require(escrow.tokenAllowed(address(token)), "token not allowed");
        require(!escrow.tokenAllowed(address(0x99)), "stray token allowed");
        require(!escrow.isBitSpent(approver, 0), "bit preset");
    }

    function testRequestEmitsAndRecordsState() external {
        _deploy();
        uint64 dl = uint64(block.timestamp + 3600);
        bytes32 id = keccak256(
            abi.encode(
                block.chainid,
                address(escrow),
                address(token),
                approver,
                RECIPIENT,
                AMOUNT,
                uint256(7),
                dl
            )
        );
        vm.expectEmit(true, true, false, true, address(escrow));
        emit IContract.Requested(id, approver, AMOUNT);
        vm.prank(OPERATOR);
        bytes32 got = escrow.request(
            address(token),
            approver,
            RECIPIENT,
            AMOUNT,
            7,
            dl
        );
        require(got == id, "request id mismatch");
        (address t, address a, uint64 ddl) = _pendingMatchesA(id, dl);
        require(t == address(token) && a == approver && ddl == dl, "pending head mismatch");
        (address r, uint256 amt, uint256 bit, uint256 filled, bool canc) = _pendingMatchesB(id);
        require(
            r == RECIPIENT && amt == AMOUNT && bit == 7 && filled == 0 && !canc,
            "pending tail mismatch"
        );
    }

    function testExecuteSettlesWithValidSignature() external {
        _deploy();
        bytes32 id = _makeRequest(5, 3600);
        _signWith(APPROVER_KEY, id);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit IContract.Settled(id, approver, RECIPIENT, AMOUNT);
        escrow.execute(id, sv, sr, ss);
        require(token.balanceOf(RECIPIENT) == AMOUNT, "recipient not paid");
        require(escrow.isBitSpent(approver, 5), "bit not spent");
        require(_filledOf(id) == AMOUNT, "filled amount not recorded");
    }

    function testCancelBlocksSettlement() external {
        _deploy();
        bytes32 id = _makeRequest(2, 3600);
        _signWith(APPROVER_KEY, id);
        vm.prank(approver);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit IContract.RequestCancelled(id, approver);
        escrow.cancel(id);
        try escrow.execute(id, sv, sr, ss) {
            revert("expected Cancelled");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Cancelled.selector)),
                "wrong error"
            );
        }
        require(token.balanceOf(RECIPIENT) == 0, "paid after cancel");
        require(!escrow.isBitSpent(approver, 2), "bit spent after cancel");
    }

    function testExecuteRejectsWrongSigner() external {
        _deploy();
        bytes32 id = _makeRequest(6, 3600);
        _signWith(0xBAD999, id);
        try escrow.execute(id, sv, sr, ss) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)),
                "wrong error"
            );
        }
        require(token.balanceOf(RECIPIENT) == 0, "paid without valid signer");
        require(!escrow.isBitSpent(approver, 6), "bit consumed without valid signer");
    }

    function testExecuteRejectsExpiredAndUnknown() external {
        _deploy();
        bytes32 id = _makeRequest(4, 100);
        _signWith(APPROVER_KEY, id);
        vm.warp(block.timestamp + 200);
        try escrow.execute(id, sv, sr, ss) {
            revert("expected Expired");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)),
                "wrong error"
            );
        }
        try escrow.execute(bytes32("unknown"), sv, sr, ss) {
            revert("expected UnknownRequest");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)),
                "wrong error"
            );
        }
        require(token.balanceOf(RECIPIENT) == 0, "paid on invalid request");
    }

    function testRequestRevertsOnBadInputs() external {
        _deploy();
        vm.startPrank(OPERATOR);
        try escrow.request(address(0x1234), approver, RECIPIENT, AMOUNT, 1, uint64(block.timestamp + 100)) {
            revert("expected TokenNotAllowed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenNotAllowed.selector)),
                "wrong error"
            );
        }
        try escrow.request(address(token), approver, RECIPIENT, 0, 1, uint64(block.timestamp + 100)) {
            revert("expected AmountZero");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AmountZero.selector)),
                "wrong error"
            );
        }
        try escrow.request(address(token), approver, RECIPIENT, AMOUNT, 1, uint64(block.timestamp)) {
            revert("expected DeadlinePassed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DeadlinePassed.selector)),
                "wrong error"
            );
        }
        try escrow.request(address(token), approver, RECIPIENT, AMOUNT, 1, uint64(block.timestamp + 2 days)) {
            revert("expected DeadlineTooLong");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DeadlineTooLong.selector)),
                "wrong error"
            );
        }
        vm.stopPrank();
    }

    function testRequestDuplicateAndAccessControl() external {
        _deploy();
        bytes32 id = _makeRequest(1, 3600);
        vm.prank(OPERATOR);
        try escrow.request(address(token), approver, RECIPIENT, AMOUNT, 1, uint64(block.timestamp + 3600)) {
            revert("expected DuplicateRequest");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DuplicateRequest.selector)), "wrong error");
        }
        vm.prank(address(0xBAD5));
        try escrow.request(address(token), approver, RECIPIENT, AMOUNT, 3, uint64(block.timestamp + 3600)) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)),
                "wrong error"
            );
        }
        vm.prank(address(0xBAD5));
        try escrow.cancel(id) {
            revert("expected NotApprover");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotApprover.selector)),
                "wrong error"
            );
        }
    }

    function testAllowTokenAddsAndEmits() external {
        _deploy();
        vm.prank(address(0xBAD5));
        try escrow.allowToken(address(0x77)) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)),
                "wrong error"
            );
        }
        vm.expectEmit(true, false, false, true, address(escrow));
        emit IContract.TokenAllowed(address(0x77));
        vm.prank(OPERATOR);
        escrow.allowToken(address(0x77));
        require(escrow.tokenAllowed(address(0x77)), "token not added");
        vm.prank(OPERATOR);
        escrow.request(address(0x77), approver, RECIPIENT, AMOUNT, 1, uint64(block.timestamp + 100));
    }
}
