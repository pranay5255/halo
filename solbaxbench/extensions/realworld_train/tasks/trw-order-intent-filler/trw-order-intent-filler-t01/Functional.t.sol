// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LaurelIntentFiller} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name = "Mock";
    string public symbol = "MCK";
    uint8 public decimals = 18;
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowed;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowed[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowed[from][msg.sender] -= amount;
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract LaurelIntentFillerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant MAKER_KEY = 0x1551;
    address private constant FILLER = address(0xF177);
    address private constant FILLER_B = address(0xB0B5);

    uint8 private sv;
    bytes32 private sr;
    bytes32 private ss;

    event Filled(address indexed filler, uint256 inputAmount, uint256 payout);

    function _deploy(address input, address output, uint256 cap) internal returns (LaurelIntentFiller desk) {
        desk = new LaurelIntentFiller(
            vm.addr(MAKER_KEY),
            input,
            output,
            1000,
            2000,
            uint64(block.timestamp + 1 days),
            cap
        );
    }

    function _sign(LaurelIntentFiller desk) internal {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                desk.maker(),
                desk.inputToken(),
                desk.outputToken(),
                desk.inputTotal(),
                desk.outputTotal(),
                desk.deadline()
            )
        );
        (sv, sr, ss) = vm.sign(
            MAKER_KEY,
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest))
        );
    }

    function _signBad(LaurelIntentFiller desk) internal {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                desk.maker(),
                desk.inputToken(),
                desk.outputToken(),
                desk.inputTotal(),
                desk.outputTotal(),
                desk.deadline()
            )
        );
        (sv, sr, ss) = vm.sign(
            0x999,
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest))
        );
    }

    function _stock(LaurelIntentFiller desk, uint256 amount) internal {
        MockToken(desk.outputToken()).mint(address(desk), amount);
    }

    function _arm(LaurelIntentFiller desk, address who, uint256 amount) internal {
        address token = desk.inputToken();
        vm.prank(who);
        MockToken(token).mint(who, amount);
        vm.prank(who);
        MockToken(token).approve(address(desk), amount);
    }

    function testConstructorViewsExposed() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        require(desk.maker() == vm.addr(MAKER_KEY));
        require(desk.inputTotal() == 1000);
        require(desk.outputTotal() == 2000);
        require(desk.fillerCap() == 500);
        require(desk.filledAmount() == 0);
        require(desk.contributed(FILLER) == 0);
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                desk.maker(),
                desk.inputToken(),
                desk.outputToken(),
                uint256(1000),
                uint256(2000),
                desk.deadline()
            )
        );
        require(desk.orderDigest() == digest);
    }

    function testFirstFillPaysFiller() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 1000);
        _sign(desk);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Filled(FILLER, 400, 800);
        vm.prank(FILLER);
        desk.fill(400, sv, sr, ss);
        require(MockToken(desk.outputToken()).balanceOf(FILLER) == 800);
        require(desk.filledAmount() == 400);
        require(desk.contributed(FILLER) == 400);
    }

    function testTwoFillersPartialFills() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 500);
        _arm(desk, FILLER_B, 500);
        _sign(desk);
        vm.prank(FILLER);
        desk.fill(400, sv, sr, ss);
        vm.prank(FILLER_B);
        desk.fill(300, sv, sr, ss);
        require(desk.filledAmount() == 700);
        require(desk.contributed(FILLER) == 400);
        require(desk.contributed(FILLER_B) == 300);
        require(MockToken(desk.outputToken()).balanceOf(FILLER) == 800);
        require(MockToken(desk.outputToken()).balanceOf(FILLER_B) == 600);
    }

    function testFillExceedsOrderReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 5000);
        _stock(desk, 10000);
        _arm(desk, FILLER, 5000);
        _sign(desk);
        vm.prank(FILLER);
        try desk.fill(1001, sv, sr, ss) {
            revert("expected FillExceedsOrder");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FillExceedsOrder.selector)));
        }
        require(desk.filledAmount() == 0);
    }

    function testFillerCapExceededReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 1000);
        _sign(desk);
        vm.prank(FILLER);
        desk.fill(300, sv, sr, ss);
        vm.prank(FILLER);
        try desk.fill(300, sv, sr, ss) {
            revert("expected FillerCapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FillerCapExceeded.selector)));
        }
        require(desk.contributed(FILLER) == 300);
        require(desk.filledAmount() == 300);
    }

    function testExpiredOrderReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 1000);
        _sign(desk);
        vm.warp(desk.deadline() + 1);
        vm.prank(FILLER);
        try desk.fill(100, sv, sr, ss) {
            revert("expected OrderExpired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderExpired.selector)));
        }
        require(desk.filledAmount() == 0);
    }

    function testInvalidSignatureReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 1000);
        _signBad(desk);
        vm.prank(FILLER);
        try desk.fill(100, sv, sr, ss) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(desk.filledAmount() == 0);
    }

    function testZeroFillReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _stock(desk, 10000);
        _arm(desk, FILLER, 1000);
        _sign(desk);
        vm.prank(FILLER);
        try desk.fill(0, sv, sr, ss) {
            revert("expected ZeroFill");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroFill.selector)));
        }
    }

    function testInsufficientInventoryReverts() external {
        LaurelIntentFiller desk = _deploy(address(new MockToken()), address(new MockToken()), 500);
        _arm(desk, FILLER, 1000);
        _sign(desk);
        vm.prank(FILLER);
        try desk.fill(100, sv, sr, ss) {
            revert("expected InsufficientInventory");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientInventory.selector)));
        }
        require(desk.filledAmount() == 0);
    }
}
